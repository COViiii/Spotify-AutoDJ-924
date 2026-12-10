#import <Foundation/Foundation.h>
#include <math.h>
// Diagnostic-only binding of the complete ordered GetQueue projection. UI maps
// remain runtime policy/ownership evidence. GetQueue may enrich the native deque
// record, so its full map alone is not proof of native renderer-map equality.
static inline NSDictionary *SGAutoDJCurrentRefreshBindQueue(NSDictionary *candidate, NSDictionary *queue, double now) {
    if (!candidate || !queue || !isfinite(now) || now < 0) return nil;
    NSNumber *received=queue[@"receivedAt"], *generation=queue[@"acceptedGeneration"];
    if (![received isKindOfClass:NSNumber.class] || ![generation isKindOfClass:NSNumber.class] ||
        CFGetTypeID((__bridge CFTypeRef)generation)==CFBooleanGetTypeID() || generation.doubleValue<1 ||
        !isfinite(generation.doubleValue) || floor(generation.doubleValue)!=generation.doubleValue ||
        !isfinite(received.doubleValue) || received.doubleValue<0 || now<received.doubleValue || now-received.doubleValue>1) return nil;
    NSMutableArray *binding=[NSMutableArray new];
    for (NSString *key in @[@"sessionID",@"contextURI",@"playbackID",@"uri",@"uid",@"controlRevision"]) {
        if (!candidate[key]) return nil; [binding addObject:candidate[key]];
    }
    if (![binding isEqual:queue[@"boundIdentity"]]) return nil;
    NSArray *next=queue[@"nextTracks"];
    if (![next isKindOfClass:NSArray.class] || !next.count || ![next[0] isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *first=next[0], *map=first[@"metadata"];
    if (![first[@"initialSegment"] isEqual:@YES] || ![first[@"complete"] isEqual:@YES] ||
        ![first[@"uri"] isEqual:candidate[@"nextURI"]] || ![first[@"uid"] isEqual:candidate[@"nextUID"]] ||
        ![first[@"canonicalMode"] isEqual:@"absent"] || ![map isKindOfClass:NSDictionary.class] ||
        map[@"vitrine.autodj.transaction"]) return nil;
    double expires=fmin([candidate[@"admissionExpiresAt"] doubleValue],received.doubleValue+1);
    if (!isfinite(expires) || expires<=now) return nil;
    NSMutableDictionary *result=[candidate mutableCopy];
    result[@"nextMetadata"]=[map copy];result[@"admissionExpiresAt"]=@(expires);
    result[@"canonicalIncomingQueueGeneration"]=generation;
    result[@"canonicalIncomingQueueReceivedAt"]=received;
    return [result copy];
}
