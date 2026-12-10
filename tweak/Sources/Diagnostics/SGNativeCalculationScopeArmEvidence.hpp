#pragma once

#import <Foundation/Foundation.h>

inline BOOL SGNativeCalculationScopeArmEvidenceValid(NSDictionary *result, BOOL controlEpochStable) {
    if (![result isKindOfClass:NSDictionary.class] ||
        ![result[@"available"] isEqual:@YES] || !controlEpochStable) return NO;

    NSDictionary *scope = [result[@"calculationScope"] isKindOfClass:NSDictionary.class]
        ? result[@"calculationScope"] : nil;
    NSDictionary *gate = [scope[@"gateOccurrence"] isKindOfClass:NSDictionary.class]
        ? scope[@"gateOccurrence"] : nil;
    if (!scope || !gate || ![scope[@"armed"] isEqual:@YES] ||
        ![scope[@"snapshotAvailable"] isEqual:@YES] ||
        ![scope[@"observationOnly"] isEqual:@YES] ||
        ![gate[@"armed"] isEqual:@YES] ||
        ![gate[@"snapshotAvailable"] isEqual:@YES] ||
        ![gate[@"observationOnly"] isEqual:@YES] ||
        ![gate[@"nativeArgumentsChanged"] isEqual:@NO] ||
        ![gate[@"rendererVerified"] isEqual:@NO]) return NO;

    id source = result[@"incomingIdentitySource"];
    if ([source isEqual:@"held-first-forward-deque"]) {
        NSDictionary *proof = [result[@"incomingFirstForwardProof"] isKindOfClass:NSDictionary.class]
            ? result[@"incomingFirstForwardProof"] : nil;
        return proof && [proof[@"exact"] isEqual:@YES] &&
            [proof[@"controlStable"] isEqual:@YES];
    }
    return [source isEqual:@"held-context-catalogue"];
}
