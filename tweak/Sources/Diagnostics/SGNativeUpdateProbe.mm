#if SG_DRIVER
#import "SGNativeUpdateProbe.h"
#include <atomic>
#include <cstring>
#include <string>
#include <cstddef>
#include <cstdint>
#include <limits>

extern "C" {
uintptr_t SGNativeUpdateOriginalTarget __attribute__((visibility("hidden"))) = 0;
uintptr_t SGNativeContextPublishOriginalTarget __attribute__((visibility("hidden"))) = 0;
uintptr_t SGNativeContextUpdateOriginalTarget __attribute__((visibility("hidden"))) = 0;
uintptr_t SGNativeAuthorityUpdateOriginalTarget __attribute__((visibility("hidden"))) = 0;
uintptr_t SGNativeNodeRulesUpdateOriginalTarget __attribute__((visibility("hidden"))) = 0;
}
namespace {
constexpr size_t kIdentityBytes = 1024, kEventCapacity = 64, kMetadataEntries = 4096;
constexpr size_t kRecipeBytes = 65536;
static_assert(sizeof(std::string) == 0x18 && alignof(std::string) == 8, "verified native libc++ string ABI");
struct UpdateEvent {
    uint64_t sequence = 0;
    uint64_t metadataCount = 0, pages = 0, tracks = 0, uriMatchCount = 0, uidMatchCount = 0, exactMatchCount = 0;
    bool nodeRulesUpdate = false, nodeRulesMatches = false, stateMatches = false, authorityMatchesAtEntry = false;
    bool dispatchBindingCaptured = false, dispatchAuthorityMatches = false;
    uint64_t dispatchBindingSequence = 0;
    bool authorityUpdate = false, authorityMatches = false, contextUpdate = false, callerVerified = false, contextAligned = false;
    uintptr_t callerImageOffset = 0;
    bool published = false, publisherMatches = false, contextMatches = false, contextInspected = false, contextValid = false;
    bool sessionMatches = false, trackAligned = false;
    bool uriMatches = false, uidMatches = false, metadataInspected = false;
    bool metadataValid = false, recipePresent = false, modeAuto = false;
};
struct Recorder {
    std::atomic_flag lock = ATOMIC_FLAG_INIT;
    std::atomic<bool> armed{false};
    std::atomic<uint64_t> contentionDropped{0};
    const void *expectedThis = nullptr, *expectedPublisher = nullptr, *expectedAuthority = nullptr, *expectedNodeRules = nullptr;
    const void *dispatchAuthority = nullptr;
    uint64_t dispatchBindingSequence = 0;
    uintptr_t imageBase = 0, executableEnd = 0;
    bool contextUpdatesEnabled = false;
    char uri[kIdentityBytes] = {}, uid[kIdentityBytes] = {};
    size_t uriBytes = 0, uidBytes = 0, count = 0;
    uint64_t epoch = 0, calls = 0;
    bool budgetExhausted = false;
    UpdateEvent events[kEventCapacity] = {};
};
Recorder recorder;

// The known native object owns these strings. No copies, destruction, allocation,
// exception-capable operations or external/native calls occur in the observer.
bool equalIdentity(const std::string &value, const char *expected, size_t bytes) noexcept {
    return value.size() == bytes && bytes <= kIdentityBytes &&
           std::memcmp(value.data(), expected, bytes) == 0;
}
bool equalLiteral(const std::string &value, const char *literal, size_t bytes) noexcept {
    return value.size() == bytes && std::memcmp(value.data(), literal, bytes) == 0;
}
//10715ECE4/1044116A0 and10619EDBC→105FE7EAC→1034E9C30 prove
// metadata has begin/count at0/8, sorted records stride48, key0/value24.
// See native-metadata-accessor-proof.txt. This is NOT a std::map ABI.
void inspectMetadata(const uint8_t *track, UpdateEvent &event) noexcept {
    event.metadataInspected = true;
    uintptr_t begin = 0;
    uint64_t count = 0;
    std::memcpy(&begin, track + 0x30, sizeof(begin));
    std::memcpy(&count, track + 0x38, sizeof(count));
    event.metadataCount = count;
    if (count > kMetadataEntries || (count && !begin) || begin % alignof(std::string) ||
        (count && count > (UINTPTR_MAX - begin) / 0x30)) return;
    bool seenRecipe = false, seenMode = false;
    for (size_t index = 0; index < count; ++index) {
        const uint8_t *entry = reinterpret_cast<const uint8_t *>(begin + index * 0x30);
        const std::string &key = *reinterpret_cast<const std::string *>(entry);
        if (key.size() > kIdentityBytes) return;
        if (equalLiteral(key, "automix.auto_transition_recipe", sizeof("automix.auto_transition_recipe") - 1)) {
            if (seenRecipe) return;
            seenRecipe = true;
            const std::string &value = *reinterpret_cast<const std::string *>(entry + 0x18);
            if (value.size() > kRecipeBytes) return;
            event.recipePresent = !value.empty();
        } else if (equalLiteral(key, "automix.mode", sizeof("automix.mode") - 1)) {
            if (seenMode) return;
            seenMode = true;
            const std::string &value = *reinterpret_cast<const std::string *>(entry + 0x18);
            if (value.size() > kIdentityBytes) return;
            event.modeAuto = equalLiteral(value, "auto", 4);
        }
    }
    event.metadataValid = true;
}

//1076DADB4/109B1925C: optional Context.pages at48/presence60;
// page stride68, optional tracks at30/presence48, track stride48.
// Only already-owned native memory is inspected. No pointers escape the callback.
bool boundedSpan(uintptr_t begin, uintptr_t end, size_t stride, size_t limit, size_t *count) noexcept {
    if (end < begin || begin % 8 || end % 8 || ((end - begin) % stride) ||
        (end != begin && !begin)) return false;
    *count = (end - begin) / stride;
    return *count <= limit;
}
void inspectContext(const uint8_t *context, UpdateEvent &event) noexcept {
    event.contextInspected = true;
    if (context[0x60] > 1) return;
    if (!context[0x60]) { event.contextValid = true; return; }
    uintptr_t begin = 0, end = 0;
    std::memcpy(&begin, context + 0x48, 8); std::memcpy(&end, context + 0x50, 8);
    size_t pages = 0;
    if (!boundedSpan(begin, end, 0x68, 256, &pages)) return;
    const uint8_t *matched = nullptr;
    for (size_t p = 0; p < pages; ++p) {
        const uint8_t *page = reinterpret_cast<const uint8_t *>(begin + p * 0x68);
        ++event.pages;
        if (page[0x48] > 1) return;
        if (!page[0x48]) continue;
        uintptr_t tb = 0, te = 0;
        std::memcpy(&tb, page + 0x30, 8); std::memcpy(&te, page + 0x38, 8);
        size_t tracks = 0;
        if (!boundedSpan(tb, te, 0x48, 8192, &tracks) || tracks > 8192 - event.tracks) return;
        for (size_t t = 0; t < tracks; ++t) {
            const uint8_t *record = reinterpret_cast<const uint8_t *>(tb + t * 0x48);
            ++event.tracks;
            bool uri = equalIdentity(*reinterpret_cast<const std::string *>(record), recorder.uri, recorder.uriBytes);
            bool uid = equalIdentity(*reinterpret_cast<const std::string *>(record + 0x18), recorder.uid, recorder.uidBytes);
            event.uriMatchCount += uri; event.uidMatchCount += uid;
            if (uri && uid) { ++event.exactMatchCount; matched = record; }
        }
    }
    // A duplicate exact occurrence is ambiguous; never classify metadata from one.
    if (event.exactMatchCount > 1) return;
    event.contextValid = true;
    event.uriMatches = event.uriMatchCount != 0; event.uidMatches = event.uidMatchCount != 0;
    if (event.exactMatchCount == 1) { event.trackAligned = true; inspectMetadata(matched, event); }
}
void appendEvent(const UpdateEvent &event) noexcept {
    recorder.events[recorder.count++] = event;
    if (recorder.count == kEventCapacity) {
        recorder.budgetExhausted = true;
        recorder.armed.store(false, std::memory_order_release);
    }
    recorder.lock.clear(std::memory_order_release);
}

bool prepareIdentity(NSString *value, char *output, size_t *size) {
    if (![value isKindOfClass:NSString.class] || value.length == 0 || value.length > kIdentityBytes) return false;
    NSData *bytes = [value dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
    if (!bytes || bytes.length == 0 || bytes.length > kIdentityBytes || std::memchr(bytes.bytes, 0, bytes.length)) return false;
    std::memcpy(output, bytes.bytes, bytes.length);
    *size = bytes.length;
    return true;
}
}

extern "C" void SGNativeUpdateObserve(void *session, const void *track, const void *options, void *sret) noexcept {
    (void)options; (void)sret;
    if (!recorder.armed.load(std::memory_order_acquire)) return;
    if (recorder.lock.test_and_set(std::memory_order_acquire)) {
        recorder.contentionDropped.fetch_add(1, std::memory_order_relaxed);
        return;
    }
    // Arm/stop may race admission. Configuration cannot change while locked.
    if (!recorder.armed.load(std::memory_order_acquire)) {
        recorder.lock.clear(std::memory_order_release); return;
    }
    UpdateEvent event;
    event.sequence = ++recorder.calls;
    event.sessionMatches = session == recorder.expectedThis;
    if (event.sessionMatches && track && reinterpret_cast<uintptr_t>(track) % alignof(std::string) == 0 &&
        reinterpret_cast<uintptr_t>(track) <= UINTPTR_MAX - 0x48) {
        event.trackAligned = true;
        const uint8_t *record = static_cast<const uint8_t *>(track);
        event.uriMatches = equalIdentity(*reinterpret_cast<const std::string *>(record), recorder.uri, recorder.uriBytes);
        event.uidMatches = equalIdentity(*reinterpret_cast<const std::string *>(record + 0x18), recorder.uid, recorder.uidBytes);
        // Both identities belong to THIS supplied record, before any map read.
        if (event.uriMatches && event.uidMatches) inspectMetadata(record, event);
    }
    appendEvent(event);
}

extern "C" void SGNativeContextPublishObserve(void *publisher, const void *state, const void *context, const void *options, uintptr_t originalLR) noexcept {
    (void)state; (void)options;
    if (!recorder.armed.load(std::memory_order_acquire)) return;
    if (recorder.lock.test_and_set(std::memory_order_acquire)) {
        recorder.contentionDropped.fetch_add(1, std::memory_order_relaxed); return;
    }
    if (!recorder.armed.load(std::memory_order_acquire) || !recorder.expectedPublisher) {
        recorder.lock.clear(std::memory_order_release); return;
    }
    UpdateEvent event;
    event.sequence = ++recorder.calls; event.published = true;
    event.callerVerified = recorder.contextUpdatesEnabled && originalLR % 4 == 0 &&
        originalLR >= recorder.imageBase && originalLR - recorder.imageBase >= 4 && originalLR < recorder.executableEnd;
    if (event.callerVerified) event.callerImageOffset = originalLR - recorder.imageBase;
    event.publisherMatches = publisher == recorder.expectedPublisher;
    event.contextMatches = reinterpret_cast<uintptr_t>(context) == reinterpret_cast<uintptr_t>(recorder.expectedThis) + 0x1088;
    if (event.publisherMatches && event.contextMatches)
        inspectContext(static_cast<const uint8_t *>(context), event);
    appendEvent(event);
}

extern "C" void SGNativeContextUpdateObserve(void *session, const void *context, const void *options, void *opaqueSret, uintptr_t originalLR) noexcept {
    (void)options; (void)opaqueSret;
    if (!recorder.armed.load(std::memory_order_acquire)) return;
    if (recorder.lock.test_and_set(std::memory_order_acquire)) {
        recorder.contentionDropped.fetch_add(1, std::memory_order_relaxed); return;
    }
    if (!recorder.armed.load(std::memory_order_acquire) || !recorder.contextUpdatesEnabled) {
        recorder.lock.clear(std::memory_order_release); return;
    }
    UpdateEvent event;
    event.sequence = ++recorder.calls; event.contextUpdate = true;
    event.sessionMatches = session == recorder.expectedThis;
    // The captured return PC is normalized only after main executable-range checks.
    event.callerVerified = originalLR % 4 == 0 && originalLR >= recorder.imageBase &&
        originalLR - recorder.imageBase >= 4 && originalLR < recorder.executableEnd;
    if (event.callerVerified) event.callerImageOffset = originalLR - recorder.imageBase;
    const uintptr_t address = reinterpret_cast<uintptr_t>(context);
    event.contextAligned = context && address % 8 == 0 && address <= UINTPTR_MAX - 0x68;
    // Context is an incoming native argument (commonly a stack copy), not the cached address.
    if (event.sessionMatches && event.contextAligned)
        inspectContext(static_cast<const uint8_t *>(context), event);
    appendEvent(event);
}

extern "C" void SGNativeAuthorityUpdateObserve(void *authority, const void *context, const void *key, const void *options, uintptr_t originalLR) noexcept {
    (void)key; (void)options;
    if (!recorder.armed.load(std::memory_order_acquire)) return;
    if (recorder.lock.test_and_set(std::memory_order_acquire)) {
        recorder.contentionDropped.fetch_add(1, std::memory_order_relaxed); return;
    }
    if (!recorder.armed.load(std::memory_order_acquire) || !recorder.expectedAuthority) {
        recorder.lock.clear(std::memory_order_release); return;
    }
    UpdateEvent event;
    event.sequence = ++recorder.calls; event.authorityUpdate = true;
    event.authorityMatches = authority == recorder.expectedAuthority;
    event.dispatchAuthorityMatches = recorder.dispatchAuthority && authority == recorder.dispatchAuthority;
    event.dispatchBindingSequence = recorder.dispatchBindingSequence;
    event.callerVerified = originalLR % 4 == 0 && originalLR >= recorder.imageBase &&
        originalLR - recorder.imageBase >= 4 && originalLR < recorder.executableEnd;
    if (event.callerVerified) event.callerImageOffset = originalLR - recorder.imageBase;
    const uintptr_t address = reinterpret_cast<uintptr_t>(context);
    event.contextAligned = context && address % 8 == 0 && address <= UINTPTR_MAX - 0x68;
    if ((event.authorityMatches || event.dispatchAuthorityMatches) && event.contextAligned)
        inspectContext(static_cast<const uint8_t *>(context), event);
    appendEvent(event);
}

extern "C" void SGNativeNodeRulesUpdateObserve(void *nodeRules, const void *state, const void *context,
    const void *options, uintptr_t originalLR) noexcept {
    (void)options;
    if (!recorder.armed.load(std::memory_order_acquire)) return;
    if (recorder.lock.test_and_set(std::memory_order_acquire)) {
        recorder.contentionDropped.fetch_add(1, std::memory_order_relaxed); return;
    }
    if (!recorder.armed.load(std::memory_order_acquire) || !recorder.expectedNodeRules) {
        recorder.lock.clear(std::memory_order_release); return;
    }
    UpdateEvent event;
    event.sequence = ++recorder.calls; event.nodeRulesUpdate = true;
    event.nodeRulesMatches = nodeRules == recorder.expectedNodeRules;
    event.stateMatches = reinterpret_cast<uintptr_t>(state) == reinterpret_cast<uintptr_t>(recorder.expectedThis) + 0x18;
    event.contextMatches = reinterpret_cast<uintptr_t>(context) == reinterpret_cast<uintptr_t>(recorder.expectedThis) + 0x1088;
    event.callerVerified = originalLR % 4 == 0 && originalLR >= recorder.imageBase &&
        originalLR - recorder.imageBase >= 4 && originalLR < recorder.executableEnd;
    if (event.callerVerified) event.callerImageOffset = originalLR - recorder.imageBase;
    const uintptr_t address = reinterpret_cast<uintptr_t>(context);
    event.contextAligned = context && address % 8 == 0 && address <= UINTPTR_MAX - 0x68;
    //102C98FC8/1084825BC/109A529E4 bind THIS node's owned provider at+9B8.
    // Native calling ownership keeps the matching child alive for this pre-call
    // observation. Never dereference a saved owner or an unrelated child.
    if (event.nodeRulesMatches) {
        uintptr_t provider = 0;
        std::memcpy(&provider, static_cast<const uint8_t *>(nodeRules) + 0x9B8, sizeof(provider));
        event.authorityMatchesAtEntry = provider == reinterpret_cast<uintptr_t>(recorder.expectedAuthority);
        if (event.stateMatches && event.contextAligned)
            inspectContext(static_cast<const uint8_t *>(context), event);
        // A live provider may replace the one observed at arm. Bind ONLY from
        // this exact publication's cached context, state and unique valid source.
        // Save identity bits only; authority callbacks never dereference this.
        if (event.stateMatches && event.contextMatches && event.contextValid &&
            event.exactMatchCount == 1 && event.metadataValid && provider &&
            provider % alignof(uintptr_t) == 0 && provider <= UINTPTR_MAX - 0x30) {
            recorder.dispatchAuthority = reinterpret_cast<const void *>(provider);
            recorder.dispatchBindingSequence = event.sequence;
            event.dispatchBindingCaptured = true;
        }
    }
    // Rejected/copied/mismatched publications preserve the previous valid binding.
    event.dispatchBindingSequence = recorder.dispatchBindingSequence;
    appendEvent(event);
}

extern "C" BOOL SGNativeUpdateProbeArmOnCore(const void *expectedThis, NSString *sourceURI,
                                            NSString *sourceUID, BOOL sessionValidated, NSString **error) {
    return SGNativeUpdateProbeArmWithPublisherOnCore(expectedThis, nullptr, sourceURI, sourceUID, sessionValidated, error);
}
namespace {
BOOL armRecorder(const void *expectedThis, const void *expectedPublisher, const void *expectedAuthority,
    NSString *sourceURI, NSString *sourceUID, uintptr_t imageBase, uintptr_t executableEnd,
    BOOL contextUpdatesEnabled, BOOL sessionValidated, NSString **error, const void *expectedNodeRules = nullptr) {
    if (error) *error = nil;
    char uri[kIdentityBytes] = {}, uid[kIdentityBytes] = {};
    size_t uriBytes = 0, uidBytes = 0;
    if ((contextUpdatesEnabled && (!imageBase || imageBase % 4 || executableEnd % 4 ||
            executableEnd <= imageBase || executableEnd - imageBase <= 4)) ||
        (expectedNodeRules && (reinterpret_cast<uintptr_t>(expectedNodeRules) % alignof(uintptr_t) ||
            reinterpret_cast<uintptr_t>(expectedNodeRules) > UINTPTR_MAX - 0x9C0)) ||
        !sessionValidated || !expectedThis || reinterpret_cast<uintptr_t>(expectedThis) % alignof(uintptr_t) ||
        reinterpret_cast<uintptr_t>(expectedThis) > UINTPTR_MAX - 0x10f0 ||
        (expectedPublisher && reinterpret_cast<uintptr_t>(expectedPublisher) % alignof(uintptr_t)) ||
        (expectedAuthority && (reinterpret_cast<uintptr_t>(expectedAuthority) % alignof(uintptr_t) ||
            reinterpret_cast<uintptr_t>(expectedAuthority) > UINTPTR_MAX - 0x30)) ||
        !prepareIdentity(sourceURI, uri, &uriBytes) || !prepareIdentity(sourceUID, uid, &uidBytes)) {
        if (error) *error = @"Update probe requires verified session identity and nonempty UTF-8 URI/UID of at most1024 bytes without NUL";
        return NO;
    }
    if (recorder.lock.test_and_set(std::memory_order_acquire)) {
        if (error) *error = @"Update probe recorder is busy";
        return NO;
    }
    recorder.armed.store(false, std::memory_order_release);
    recorder.expectedThis = expectedThis; recorder.expectedPublisher = expectedPublisher; recorder.expectedAuthority = expectedAuthority;
    recorder.expectedNodeRules = expectedNodeRules;
    recorder.dispatchAuthority = nullptr; recorder.dispatchBindingSequence = 0;
    recorder.imageBase = imageBase; recorder.executableEnd = executableEnd;
    recorder.contextUpdatesEnabled = contextUpdatesEnabled;
    std::memcpy(recorder.uri, uri, sizeof(uri)); std::memcpy(recorder.uid, uid, sizeof(uid));
    recorder.uriBytes = uriBytes; recorder.uidBytes = uidBytes;
    recorder.count = 0; recorder.calls = 0; recorder.budgetExhausted = false;
    ++recorder.epoch;
    recorder.contentionDropped.store(0, std::memory_order_relaxed);
    std::memset(recorder.events, 0, sizeof(recorder.events));
    recorder.armed.store(true, std::memory_order_release);
    recorder.lock.clear(std::memory_order_release);
    return YES;
}
} // namespace
extern "C" BOOL SGNativeUpdateProbeArmWithPublisherOnCore(const void *expectedThis, const void *expectedPublisher,
    NSString *sourceURI, NSString *sourceUID, BOOL sessionValidated, NSString **error) {
    return armRecorder(expectedThis, expectedPublisher, nullptr, sourceURI, sourceUID, 0, 0, NO, sessionValidated, error);
}
extern "C" BOOL SGNativeUpdateProbeArmWithContextUpdateOnCore(const void *expectedThis, const void *expectedPublisher,
    NSString *sourceURI, NSString *sourceUID, uintptr_t imageBase, uintptr_t executableEnd,
    BOOL sessionValidated, NSString **error) {
    return armRecorder(expectedThis, expectedPublisher, nullptr, sourceURI, sourceUID, imageBase, executableEnd, YES, sessionValidated, error);
}
extern "C" BOOL SGNativeUpdateProbeArmWithAuthorityOnCore(const void *expectedThis, const void *expectedPublisher,
    const void *expectedAuthority, NSString *sourceURI, NSString *sourceUID, uintptr_t imageBase,
    uintptr_t executableEnd, BOOL sessionValidated, NSString **error) {
    if (!expectedAuthority) { if (error) *error = @"Authority probe requires a verified provider owner"; return NO; }
    return armRecorder(expectedThis, expectedPublisher, expectedAuthority, sourceURI, sourceUID,
        imageBase, executableEnd, YES, sessionValidated, error);
}
extern "C" BOOL SGNativeUpdateProbeArmWithNodeRulesOnCore(const void *expectedThis, const void *expectedPublisher,
    const void *expectedAuthority, const void *expectedNodeRules, NSString *sourceURI, NSString *sourceUID,
    uintptr_t imageBase, uintptr_t executableEnd, BOOL sessionValidated, NSString **error) {
    if (!expectedNodeRules || !expectedAuthority || !expectedPublisher) {
        if (error) *error = @"Node-rules probe requires verified child, authority, and publisher owners"; return NO;
    }
    return armRecorder(expectedThis, expectedPublisher, expectedAuthority, sourceURI, sourceUID,
        imageBase, executableEnd, YES, sessionValidated, error, expectedNodeRules);
}
extern "C" void SGNativeUpdateProbeStop(void) {
    recorder.armed.store(false, std::memory_order_release);
}
extern "C" NSDictionary *SGNativeUpdateProbeStatus(void) {
    UpdateEvent events[kEventCapacity];
    size_t count = 0; uint64_t epoch = 0, calls = 0, dispatchSequence = 0; bool budget = false, dispatchBound = false;
    if (recorder.lock.test_and_set(std::memory_order_acquire))
        return @{@"armed": @(recorder.armed.load(std::memory_order_acquire)), @"snapshotBusy": @YES,
                 @"dropped": @(recorder.contentionDropped.load(std::memory_order_relaxed)), @"readOnly": @YES};
    count = recorder.count; epoch = recorder.epoch; calls = recorder.calls; budget = recorder.budgetExhausted;
    dispatchSequence = recorder.dispatchBindingSequence; dispatchBound = recorder.dispatchAuthority != nullptr;
    std::memcpy(events, recorder.events, count * sizeof(UpdateEvent));
    const bool armed = recorder.armed.load(std::memory_order_acquire);
    const uint64_t dropped = recorder.contentionDropped.load(std::memory_order_relaxed);
    recorder.lock.clear(std::memory_order_release);
    NSMutableArray *rows = [NSMutableArray arrayWithCapacity:count];
    for (size_t i = 0; i < count; ++i) {
        const UpdateEvent &e = events[i];
        NSMutableDictionary *row = [@{@"kind": e.nodeRulesUpdate ? @"node-rules-update-input" : e.authorityUpdate ? @"authority-update-input" : e.contextUpdate ? @"context-update-input" : e.published ? @"context-published" : @"track-input", @"sequence": @(e.sequence), @"sessionMatches": @(e.sessionMatches),
            @"trackAligned": @(e.trackAligned), @"uriMatches": @(e.uriMatches), @"uidMatches": @(e.uidMatches),
            @"metadataInspected": @(e.metadataInspected), @"metadataValid": @(e.metadataValid)} mutableCopy];
        if (e.contextUpdate || e.published || e.authorityUpdate || e.nodeRulesUpdate) {
            row[@"callerVerified"] = @(e.callerVerified);
            if (e.contextUpdate || e.authorityUpdate || e.nodeRulesUpdate) row[@"contextAligned"] = @(e.contextAligned);
            if (e.callerVerified) row[@"callerImageOffset"] = @(e.callerImageOffset);
        }
        if (e.published || e.contextUpdate || e.authorityUpdate || e.nodeRulesUpdate) {
            if (e.nodeRulesUpdate) {
                row[@"nodeRulesMatches"] = @(e.nodeRulesMatches); row[@"stateMatches"] = @(e.stateMatches);
                row[@"contextMatches"] = @(e.contextMatches); row[@"authorityMatchesAtEntry"] = @(e.authorityMatchesAtEntry);
                row[@"dispatchBindingCaptured"] = @(e.dispatchBindingCaptured);
                row[@"dispatchBindingSequence"] = @(e.dispatchBindingSequence);
            }
            if (e.authorityUpdate) {
                row[@"authorityMatches"] = @(e.authorityMatches); // Backwards-compatible initial binding.
                row[@"initialAuthorityMatches"] = @(e.authorityMatches);
                row[@"dispatchAuthorityMatches"] = @(e.dispatchAuthorityMatches);
                row[@"dispatchBindingSequence"] = @(e.dispatchBindingSequence);
            }
            if (e.published) { row[@"publisherMatches"] = @(e.publisherMatches); row[@"contextMatches"] = @(e.contextMatches); }
            row[@"contextInspected"] = @(e.contextInspected); row[@"contextValid"] = @(e.contextValid);
            row[@"pages"] = @(e.pages); row[@"tracks"] = @(e.tracks);
            row[@"uriMatchCount"] = @(e.uriMatchCount); row[@"uidMatchCount"] = @(e.uidMatchCount);
            row[@"exactMatchCount"] = @(e.exactMatchCount);
        }
        if (e.metadataInspected) row[@"metadataCount"] = @(e.metadataCount);
        if (e.metadataValid) {
            row[@"recipePresent"] = @(e.recipePresent); row[@"modeAuto"] = @(e.modeAuto);
        }
        [rows addObject:row];
    }
    return @{@"armed": @(armed), @"snapshotBusy": @NO, @"readOnly": @YES, @"epoch": @(epoch),
        @"count": @(count), @"calls": @(calls), @"capacity": @(kEventCapacity), @"dropped": @(dropped),
        @"budgetExhausted": @(budget), @"dispatchBindingAvailable": @(dispatchBound),
        @"dispatchBindingSequence": @(dispatchSequence), @"events": rows, @"timing": @"before-original-call",
        @"scope": @"node_rules/authority/track/context update inputs and post-assignment pre-fanout cached context; forwarding/results and later retention are not observed"};
}
#endif
