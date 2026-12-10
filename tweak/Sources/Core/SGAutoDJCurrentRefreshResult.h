#pragma once
#import <Foundation/Foundation.h>

// Retain the adapter's immutable REQUEST identity separately from Core evidence.
// Fill missing echoes only for explicit retryable non-invocations; never repair
// missing/conflicting native terminal evidence with requested values.
// Only Core may supply nativeReceipt/receiptIdentityVerified or terminal evidence.
static inline NSDictionary *SGAutoDJCurrentRefreshResultForCandidate(NSDictionary *candidate,
                                                                    NSDictionary *answer) {
    NSMutableDictionary *result=[answer isKindOfClass:NSDictionary.class]?[answer mutableCopy]:[NSMutableDictionary dictionary];
    NSMutableDictionary *requestIdentity=[NSMutableDictionary dictionary];
    const BOOL knownNonInvocation=[result[@"invoked"]isEqual:@NO]&&
        ![result[@"nativeCallInvoked"]isEqual:@YES]&&[result[@"acceptanceUnknown"]isEqual:@NO]&&
        [result[@"retryAllowed"]isEqual:@YES];
    for(NSString *key in @[@"sessionID",@"contextURI",@"playbackID",@"uri",@"uid",@"controlRevision"]){
        if(!candidate[key])continue;
        requestIdentity[key]=[candidate[key] copy];
        if(knownNonInvocation&&!result[key])result[key]=requestIdentity[key];
    }
    result[@"requestIdentity"]=[requestIdentity copy];
    BOOL restoration=[candidate[@"restoration"]isEqual:@YES];
    result[@"restoration"]=@(restoration);result[@"rendererVerified"]=@NO;
    // A known non-invocation can be retried from a new snapshot. Do not infer this
    // from a missing flag, a reader error string, or an admitted/unknown operation.
    if(restoration&&!result[@"cleanupOutcome"]&&knownNonInvocation)
        result[@"cleanupOutcome"]=@"deferred";
    return [result copy];
}
