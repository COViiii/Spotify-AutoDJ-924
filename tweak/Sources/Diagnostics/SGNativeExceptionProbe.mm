#if SG_DRIVER
#import "SGNativeExceptionProbe.h"
#import "Core/SGRebind.h"
#import "Core/SGLog.h"
#include <atomic>
#include <cxxabi.h>
#include <dlfcn.h>
#include <execinfo.h>
#include <exception>
#include <stdexcept>
#include <string>
#import <objc/runtime.h>
#import <objc/objc-exception.h>
#include <errno.h>
#include <fcntl.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <type_traits>
#include <typeinfo>

// Local libc++abi cxxabi.h: __cxa_throw(void *, std::type_info *, void (*)(void *)).
// Derive the forwarding type from that declaration rather than guessing its ABI.
using ThrowFunction = decltype(&__cxxabiv1::__cxa_throw);
static ThrowFunction originalThrow;
static bool installed, installedObjCRaise, installedObjCImport, installedTerminateImport, installedStoiImport;
using RaiseFunction = void (*)(id, SEL);
using ObjCThrowFunction = decltype(&objc_exception_throw);
static RaiseFunction originalRaise;
static ObjCThrowFunction originalObjCThrow;
using TerminateFunction = decltype(&std::terminate);
static TerminateFunction originalTerminate;
using StoiFunction = decltype(static_cast<int (*)(const std::string &, size_t *, int)>(&std::stoi));
static StoiFunction originalStoi;
struct StoiFailure {
    std::exception_ptr exception;
    uint64_t arm = 0;
    size_t inputBytes = 0;
    int base = 0, frameCount = 0;
    char input[161] = {};
    void *frames[24] = {};
};
// One retained failure per thread. Benign caught conversions consume no event;
// only a terminate with the identical exception and arming may emit this record.
static thread_local StoiFailure lastStoiFailure;
static thread_local bool insideProbe;
// High bits identify an arming; low four bits are its remaining eight events.
// One CAS both claims an event and retains its original arming identity.
static std::atomic<uint64_t> armState{0};
static std::atomic<uint64_t> observed{0};
static std::atomic<int> logFD{-1}; // Published once; deliberately never closed/reused.
static std::atomic<uint64_t> reservedBytes{0}, writtenBytes{0};
static std::atomic<bool> writeFailed{false};
static std::atomic_flag commandBusy = ATOMIC_FLAG_INIT;
static const uint64_t fileBudget = 256 * 1024, recordBudget = 2048;
static NSString *const relativePath = @"Library/Caches/spotifyglass-driver/native-exceptions.log";
static_assert(ATOMIC_LLONG_LOCK_FREE == 2, "Exception probe requires lock-free counters");

// Driver thread only. Reserve eight full records before publishing a new arming.
// Unused reservations are retained: old render/throw threads may still own them.
static BOOL preparePersistentLog(NSString **error) {
    if (logFD.load(std::memory_order_acquire) < 0) {
        NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:relativePath];
        NSError *directoryError = nil;
        if (![NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent
                withIntermediateDirectories:YES attributes:nil error:&directoryError]) {
            if (error) *error = @"Cannot create native exception cache directory";
            return NO;
        }
        int fd = open(path.fileSystemRepresentation, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0600);
        if (fd < 0) { if (error) *error = @"Cannot open native exception log"; return NO; }
        // Retain even a rejected descriptor, so no concurrent throw can encounter fd reuse.
        logFD.store(fd, std::memory_order_release);
        struct stat info;
        if (fstat(fd, &info) || !S_ISREG(info.st_mode) || info.st_size < 0 ||
            (uint64_t)info.st_size > fileBudget || fchmod(fd, 0600)) {
            reservedBytes.store(fileBudget, std::memory_order_relaxed);
            if (error) *error = @"Native exception log must be a private regular file within 256 KiB";
            return NO;
        }
        reservedBytes.store((uint64_t)info.st_size, std::memory_order_relaxed);
    }
    uint64_t used = reservedBytes.load(std::memory_order_relaxed);
    while (used <= fileBudget - 8 * recordBudget) {
        if (reservedBytes.compare_exchange_weak(used, used + 8 * recordBudget,
                std::memory_order_relaxed, std::memory_order_relaxed)) return YES;
    }
    if (error) *error = @"Native exception log has no room for eight bounded records (256 KiB budget)";
    return NO;
}

static uint64_t beginRecord(void) {
    if (insideProbe) return 0;
    uint64_t state = armState.load(std::memory_order_acquire);
    while ((state & 15) && !armState.compare_exchange_weak(state, state - 1,
               std::memory_order_acq_rel, std::memory_order_acquire)) {}
    if (!(state & 15)) return 0;
    insideProbe = true;
    return state;
}
static void recordException(uint64_t state, const char *kind, const char *name, const char *reason,
                            void *const *savedFrames = nullptr, int savedCount = 0) {
    void *localFrames[24];
    void *const *frames = savedFrames ?: localFrames;
    int count = savedFrames ? MIN(24, MAX(0, savedCount)) : backtrace(localFrames, 24);
    size_t length = name ? strnlen(name, 512) : 0;
    char record[2048];
    int header = snprintf(record, sizeof record,
        "native-exception: arm=%llu event=%llu kind=%s mainBase=%p type=%.*s frames=%d",
        (unsigned long long)(state >> 4), (unsigned long long)(9 - (state & 15)), kind,
        (const void *)_dyld_get_image_header(0), (int)length, name ?: "", count);
    size_t used = header > 0 && (size_t)header < sizeof record ? (size_t)header : 0;
    if (used && reason) {
        int added = snprintf(record + used, sizeof record - used, " reason=%.*s", 240, reason);
        if (added < 0 || (size_t)added >= sizeof record - used) used = 0;
        else used += (size_t)added;
    }
    for (int i = 0; used && i < count; ++i) {
        int added = snprintf(record + used, sizeof record - used, " %p", frames[i]);
        if (added < 0 || (size_t)added >= sizeof record - used) { used = 0; break; }
        used += (size_t)added;
    }
    if (used && used < sizeof record - 1) {
        record[used++] = '\n';
        ssize_t result = write(logFD.load(std::memory_order_acquire), record, used);
        if (result > 0) writtenBytes.fetch_add((uint64_t)result, std::memory_order_relaxed);
        if (result < 0 || (size_t)result != used) writeFailed.store(true, std::memory_order_relaxed);
    } else writeFailed.store(true, std::memory_order_relaxed);
    NSString *label = name ? [[NSString alloc] initWithBytes:name length:length
        encoding:NSUTF8StringEncoding] : nil;
    NSMutableString *addresses = [NSMutableString string];
    for (int i = 0; i < count; ++i) [addresses appendFormat:@"%s%p", i ? " " : "", frames[i]];
    observed.fetch_add(1, std::memory_order_relaxed);
    // Reasons stay exclusively in the private file, never in SGLog / public os_log.
    SGLog(@"native-exception: arm=%llu event=%llu kind=%s type=%@ frames=%d %@",
        (unsigned long long)(state >> 4), (unsigned long long)(9 - (state & 15)),
        kind, label ?: @"<unavailable type name>", count, addresses);
    insideProbe = false;
}
__attribute__((noreturn)) static void probeThrow(void *object, std::type_info *type,
                                               void (*destroy)(void *)) {
    int savedErrno = errno;
    uint64_t state = beginRecord();
    if (state) recordException(state, "c++", type ? type->name() : "<null type_info>", nullptr);
    // Never inspect the C++ object, catch, suppress or replace the original throw.
    errno = savedErrno;
    originalThrow(object, type, destroy);
    __builtin_unreachable();
}
static BOOL isNSException(id object) {
    // Only the runtime-provided valid ObjC receiver is classified. Do not send
    // name/reason or inspect ivars on an arbitrary object thrown with @throw.
    Class expected = NSException.class;
    for (Class cls = object_getClass(object); cls; cls = class_getSuperclass(cls))
        if (cls == expected) return YES;
    return NO;
}
static void boundedUTF8(NSString *text, char *buffer, size_t capacity) {
    NSUInteger used = 0;
    if ([text isKindOfClass:NSString.class])
        [text getBytes:buffer maxLength:capacity - 1 usedLength:&used encoding:NSUTF8StringEncoding
            options:0 range:NSMakeRange(0, MIN(text.length, capacity - 1)) remainingRange:NULL];
    // Keep one bounded physical record; do not expose controls from a reason.
    for (NSUInteger i = 0; i < used; ++i)
        if ((unsigned char)buffer[i] < 32 || buffer[i] == 127) buffer[i] = ' ';
    buffer[used] = 0;
}
static void recordObjC(id object, const char *kind) {
    if (insideProbe || !(armState.load(std::memory_order_acquire) & 15)) return;
    if (!isNSException(object)) return;
    uint64_t state = beginRecord();
    if (!state) return;
    NSException *exception = object;
    char name[513], reason[241];
    boundedUTF8(exception.name, name, sizeof name);
    boundedUTF8(exception.reason, reason, sizeof reason);
    recordException(state, kind, name, reason);
}
static void probeRaise(id object, SEL selector) {
    int savedErrno = errno;
    recordObjC(object, "objc-raise");
    errno = savedErrno;
    originalRaise(object, selector);
}
__attribute__((noreturn)) static void probeObjCThrow(id object) {
    int savedErrno = errno;
    recordObjC(object, "objc-throw");
    errno = savedErrno;
    originalObjCThrow(object);
    __builtin_unreachable();
}
static_assert(std::is_same<decltype(&probeObjCThrow), ObjCThrowFunction>::value,
              "Probe must match objc-exception.h's id -> noreturn void declaration");
static_assert(std::is_same<decltype(&probeThrow), ThrowFunction>::value,
              "Probe must match the local libc++abi throw declaration");

static BOOL invalidArgumentMessage(const std::type_info *type, char *message, size_t capacity) noexcept {
    if (!type || *type != typeid(std::invalid_argument)) return NO;
    std::exception_ptr current = std::current_exception();
    if (!current) return NO;
    BOOL copied = NO;
    // Rethrow only our retained diagnostic reference, never an untyped object.
    // The nested catch ends here, restoring the original active exception before
    // forwarding terminate. No original failure is suppressed or resumed.
    try { std::rethrow_exception(current); }
    catch (const std::invalid_argument &exception) {
        if (typeid(exception) == *type) {
            const char *text = exception.what();
            if (text) {
                size_t length = strnlen(text, capacity - 1);
                memcpy(message, text, length); message[length] = 0;
                for (size_t i = 0; i < length; ++i)
                    if ((unsigned char)message[i] < 32 || message[i] == 127) message[i] = ' ';
                copied = YES;
            }
        }
    } catch (...) { /* A diagnostic rethrow with another type supplies no message. */ }
    const std::type_info *after = __cxxabiv1::__cxa_current_exception_type();
    return copied && after && *after == *type;
}

static int probeStoi(const std::string &input, size_t *position, int base) {
    if (insideProbe || !(armState.load(std::memory_order_acquire) & 15))
        return originalStoi(input, position, base);
    try { return originalStoi(input, position, base); }
    catch (const std::invalid_argument &exception) {
        int savedErrno = errno;
        uint64_t state = armState.load(std::memory_order_acquire);
        if (!insideProbe && (state & 15) && typeid(exception) == typeid(std::invalid_argument)) {
            insideProbe = true;
            lastStoiFailure.exception = std::current_exception();
            lastStoiFailure.arm = state >> 4;
            lastStoiFailure.base = base;
            lastStoiFailure.inputBytes = input.size();
            size_t length = MIN(input.size(), sizeof lastStoiFailure.input - 1);
            memcpy(lastStoiFailure.input, input.data(), length);
            lastStoiFailure.input[length] = 0;
            for (size_t i = 0; i < length; ++i)
                if ((unsigned char)lastStoiFailure.input[i] < 32 || lastStoiFailure.input[i] == 127)
                    lastStoiFailure.input[i] = ' ';
            lastStoiFailure.frameCount = backtrace(lastStoiFailure.frames, 24);
            insideProbe = false;
        }
        errno = savedErrno;
        throw; // The original exception object, never a replacement or conversion.
    }
}
static_assert(std::is_same<decltype(&probeStoi), StoiFunction>::value,
              "Probe must match <string>'s narrow std::stoi overload");

[[noreturn]] static void probeTerminate(void) noexcept {
    int savedErrno = errno;
    uint64_t state = beginRecord();
    if (state) {
        // A throw originating in libc++/another image can bypass the main-image
        // throw imports. Spotify's noexcept landing pad calls __cxa_begin_catch
        // before its own std::terminate import, so query the active RTTI here.
        // No untyped payload access or replacement terminate handler. A retained,
        // typed diagnostic rethrow may read invalid_argument.what() privately.
        std::type_info *type = __cxxabiv1::__cxa_current_exception_type();
        char message[241];
        BOOL hasMessage = invalidArgumentMessage(type, message, sizeof message);
        std::exception_ptr active = std::current_exception();
        BOOL fromStoi = active && lastStoiFailure.exception == active && lastStoiFailure.arm == (state >> 4);
        if (fromStoi) {
            char details[241];
            snprintf(details, sizeof details, "stoi base=%d inputBytes=%zu input=%s what=%.40s",
                lastStoiFailure.base, lastStoiFailure.inputBytes, lastStoiFailure.input,
                hasMessage ? message : "<unavailable>");
            recordException(state, "c++-terminate-stoi", type ? type->name() : "<no active C++ exception>",
                details, lastStoiFailure.frames, lastStoiFailure.frameCount);
        } else {
            recordException(state, "c++-terminate", type ? type->name() : "<no active C++ exception>",
                hasMessage ? message : nullptr);
        }
    }
    errno = savedErrno;
    originalTerminate();
    __builtin_unreachable();
}
static_assert(std::is_same<decltype(&probeTerminate), TerminateFunction>::value,
              "Probe must match the standard noexcept noreturn terminate declaration");

__attribute__((constructor)) static void installNativeExceptionProbe(void) {
    // SGRebindImport is ctor-only and affects only Spotify's main executable.
    // Resolve first: a failed lookup leaves every native slot untouched. Seed
    // original with the resolved implementation, avoiding an unresolved lazy stub.
    void *resolved = dlsym(RTLD_DEFAULT, "__cxa_throw");
    if (resolved && resolved != reinterpret_cast<void *>(&probeThrow)) {
        originalThrow = reinterpret_cast<ThrowFunction>(resolved);
        void *forward = resolved;
        installed = SGRebindImport("__cxa_throw", reinterpret_cast<void *>(&probeThrow), &forward);
    }
    // NSException.h declares -(void)raise; install once during construction,
    // retaining its IMP before replacement. The global method remains disarmed
    // by the same explicit budget and always forwards its original receiver/SEL.
    Method raise = class_getInstanceMethod(NSException.class, @selector(raise));
    if (raise && method_getNumberOfArguments(raise) == 2) {
        char *returnType = method_copyReturnType(raise);
        BOOL matches = returnType && !strcmp(returnType, "v");
        free(returnType);
        IMP held = method_getImplementation(raise);
        if (matches && held && held != reinterpret_cast<IMP>(&probeRaise)) {
            originalRaise = reinterpret_cast<RaiseFunction>(held);
            method_setImplementation(raise, reinterpret_cast<IMP>(&probeRaise));
            installedObjCRaise = YES;
        }
    }
    // objc-exception.h and Spotify's import table independently verify this ABI.
    resolved = dlsym(RTLD_DEFAULT, "objc_exception_throw");
    if (resolved && resolved != reinterpret_cast<void *>(&probeObjCThrow)) {
        originalObjCThrow = reinterpret_cast<ObjCThrowFunction>(resolved);
        void *forward = resolved;
        installedObjCImport = SGRebindImport("objc_exception_throw", reinterpret_cast<void *>(&probeObjCThrow), &forward);
    }
    resolved = dlsym(RTLD_DEFAULT, "_ZSt9terminatev");
    if (resolved && resolved != reinterpret_cast<void *>(&probeTerminate)) {
        originalTerminate = reinterpret_cast<TerminateFunction>(resolved);
        void *forward = resolved;
        installedTerminateImport = SGRebindImport("_ZSt9terminatev", reinterpret_cast<void *>(&probeTerminate), &forward);
    }
    // Spotify 9.1.90 imports the libc++ narrow-string overload. Resolve its exact
    // mangled ABI; other overloads/libraries remain untouched if it is absent.
    const char *stoiSymbol = "_ZNSt3__14stoiERKNS_12basic_stringIcNS_11char_traitsIcEENS_9allocatorIcEEEEPmi";
    resolved = dlsym(RTLD_DEFAULT, stoiSymbol);
    if (resolved && resolved != reinterpret_cast<void *>(&probeStoi)) {
        originalStoi = reinterpret_cast<StoiFunction>(resolved);
        void *forward = resolved;
        installedStoiImport = SGRebindImport(stoiSymbol, reinterpret_cast<void *>(&probeStoi), &forward);
    }
}

NSDictionary *SGNativeExceptionProbeCommand(NSDictionary *params, NSString **error) {
    if (error) *error = nil;
    id action = params[@"action"] ?: @"status";
    if (![action isKindOfClass:NSString.class] ||
        ![@[@"start", @"stop", @"status"] containsObject:action]) {
        if (error) *error = @"action must be start, stop or status";
        return nil;
    }
    if (commandBusy.test_and_set(std::memory_order_acquire)) {
        if (error) *error = @"Native exception probe command busy; retry";
        return nil;
    }
    if ([action isEqualToString:@"start"]) {
        if (!(installed && originalThrow) && !(installedObjCRaise && originalRaise) &&
            !(installedObjCImport && originalObjCThrow) && !(installedTerminateImport && originalTerminate)) {
            if (error) *error = @"Native exception probe unavailable; no verified original exception route installed";
            commandBusy.clear(std::memory_order_release);
            return nil;
        }
        if (!preparePersistentLog(error)) { commandBusy.clear(std::memory_order_release); return nil; }
        uint64_t state = armState.load(std::memory_order_relaxed), next;
        do {
            uint64_t generation = ((state >> 4) + 1) & (UINT64_MAX >> 4);
            next = ((generation ?: 1) << 4) | 8;
        } while (!armState.compare_exchange_weak(state, next,
                     std::memory_order_release, std::memory_order_relaxed));
    } else if ([action isEqualToString:@"stop"]) {
        armState.fetch_and(~UINT64_C(15), std::memory_order_relaxed);
    }
    uint64_t state = armState.load(std::memory_order_relaxed);
    NSDictionary *answer = @{@"installed":@(installed), @"originalResolved":@(originalThrow != nullptr),
        @"installedObjCRaise":@(installedObjCRaise), @"installedObjCImport":@(installedObjCImport),
        @"installedTerminateImport":@(installedTerminateImport),
        @"installedStoiImport":@(installedStoiImport),
        @"armed":@((state & 15) != 0), @"remaining":@(state & 15), @"arm":@(state >> 4),
        @"maxEventsPerArm":@8, @"maxFrames":@24,
        @"observedTotal":@(observed.load(std::memory_order_relaxed)),
        @"path":relativePath, @"fileBudgetBytes":@(fileBudget), @"maxRecordBytes":@(recordBudget),
        @"reservedBytes":@(reservedBytes.load(std::memory_order_relaxed)),
        @"writtenBytesThisProcess":@(writtenBytes.load(std::memory_order_relaxed)),
        @"writeFailed":@(writeFailed.load(std::memory_order_relaxed)),
        @"scope":@"Spotify C++/ObjC throw and std::terminate imports, NSException raise; bounded private cache log and SGLog"};
    commandBusy.clear(std::memory_order_release);
    return answer;
}
#endif
