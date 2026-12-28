static NSData *promotedQueueWire(uint64_t revision, NSArray *next, NSData *current) {
 NSMutableData *wire=[NSMutableData new];
 num(wire,1,revision);bytes(wire,2,current);
 for (NSData *rowData in next) bytes(wire,3,rowData);
 return wire;
}

static NSDictionary *promotedQueueWitness(NSData *wire, NSString *uri, NSString *uid,
    NSDictionary *snapshot, uint64_t generation, double receivedAt) {
 NSDictionary *decoded=SGAutoDJOrderedQueueDecode(wire,uri,uid,NULL);
 if (!decoded) return nil;
 NSMutableDictionary *witness=[decoded mutableCopy];
 witness[@"acceptedGeneration"]=@(generation);
 witness[@"receivedAt"]=@(receivedAt);
 witness[@"boundIdentity"]=@[snapshot[@"sessionID"],snapshot[@"contextURI"],snapshot[@"playbackID"],
     snapshot[@"uri"],snapshot[@"uid"],snapshot[@"controlRevision"]];
 return [witness copy];
}

static NSDictionary *promotedSnapshot(NSString *playbackID, NSString *uri, NSString *uid,
    NSString *nextURI, NSString *nextUID) {
 return @{ @"sessionID":@"sid", @"contextURI":A, @"playbackID":playbackID,
     @"uri":uri, @"uid":uid, @"nextURI":nextURI, @"nextUID":nextUID,
     @"controlRevision":@4 };
}

static NSDictionary *naturalPromotion(NSDictionary *from, NSDictionary *to, double observedAt) {
 return @{ @"kind":@"natural-next-to-current-v1", @"observedAt":@(observedAt),
     @"fromPlaybackID":from[@"playbackID"], @"toPlaybackID":to[@"playbackID"],
     @"sessionID":to[@"sessionID"], @"contextURI":to[@"contextURI"],
     @"controlRevision":to[@"controlRevision"], @"outgoingURI":from[@"uri"],
     @"outgoingUID":from[@"uid"], @"promotedURI":from[@"nextURI"],
     @"promotedUID":from[@"nextUID"] };
}

static NSDictionary *promotionProvenance(NSDictionary *priorQueue,
    NSDictionary *priorSnapshot, NSDictionary *priorAdmission, double admittedAt,
    NSDictionary *from, NSDictionary *to, double observedAt) {
 return @{ @"priorQueueWitness":priorQueue, @"priorSnapshot":priorSnapshot,
     @"priorPairAdmission":priorAdmission, @"priorAdmissionAt":@(admittedAt),
     @"naturalPromotion":naturalPromotion(from,to,observedAt) };
}

static void testPromotedManualCurrentAdmission(void) {
 NSString *DURI=@"spotify:track:3n3Ppam7vgaVa1iaRUc9Lp";
 NSDictionary *a=promotedSnapshot(@"play-A",A,@"a",B,@"q7");
 NSDictionary *b=promotedSnapshot(@"play-B",B,@"q7",C,@"q8");
 NSDictionary *c=promotedSnapshot(@"play-C",C,@"q8",DURI,@"q9");
 NSData *aCurrent=row(A,@"a",@{@"context_uri":A});
 NSData *bNext=provided(track(B,@"q7",@{}),@"queue",@[],@[]);
 NSData *cNext=provided(track(C,@"q8",@{}),@"queue",@[],@[]);
 NSData *dNext=provided(track(DURI,@"q9",@{}),@"queue",@[],@[]);
 NSDictionary *aQueue=promotedQueueWitness(promotedQueueWire(10,@[bNext,cNext],aCurrent),A,@"a",a,1,100.0);
 CHECK(aQueue!=nil);
 NSDictionary *seedAdmission=SGAutoDJOrderedEntryPreviewAdmission(aQueue,a,100.5);
 CHECK([seedAdmission[@"allowed"]isEqual:@YES]&&[seedAdmission[@"providerPolicy"]isEqual:@"manual-queue-preview"]);

 NSData *bCurrent=provided(track(B,@"q7",@{}),@"queue",@[],@[]);
 NSDictionary *bQueue=promotedQueueWitness(promotedQueueWire(11,@[cNext],bCurrent),B,@"q7",b,2,201.0);
 NSDictionary *bProof=promotionProvenance(aQueue,a,seedAdmission,100.5,a,b,200.5);
 NSDictionary *bc=SGAutoDJOrderedPromotedManualPairAdmission(bQueue,b,201.2,bProof);
 CHECK([bc[@"allowed"]isEqual:@YES]&&[bc[@"providerPolicy"]isEqual:@"manual-next-to-current-promotion-v1"]);
 CHECK(![SGAutoDJOrderedCurrentPairAdmission(bQueue,b,201.2)[@"allowed"]isEqual:@YES]);

 NSDictionary *bcProvenance=promotionProvenance(bQueue,b,bc,201.4,b,c,400.5);
 NSData *cCurrent=provided(track(C,@"q8",@{}),@"queue",@[],@[]);
 NSDictionary *cQueue=promotedQueueWitness(promotedQueueWire(12,@[dNext],cCurrent),C,@"q8",c,3,401.0);
 NSDictionary *cd=SGAutoDJOrderedPromotedManualPairAdmission(cQueue,c,401.2,bcProvenance);
 CHECK([cd[@"allowed"]isEqual:@YES]);
 NSDictionary *tail=promotedSnapshot(@"play-C",C,@"q8",A,@"a");
 NSData *tailCurrent=provided(track(C,@"q8",@{@"automix.mode":@"auto",@"manually_queued":@"true",@"is_queued":@"true"}),@"queue",@[],@[]);
 NSData *seedReturn=row(A,@"a",@{@"context_uri":A,@"iteration":@"1",@"automix.mode":@"auto"});
 NSData *seedRepeat=row(A,@"a",@{@"context_uri":A,@"iteration":@"2",@"automix.mode":@"auto"});
 NSData *seedDelimiter=row(@"spotify:delimiter",@"seed-delimiter-1",@{});
 NSMutableData *tailWire=[promotedQueueWire(12,@[seedReturn,seedDelimiter,seedRepeat],tailCurrent) mutableCopy];
 bytes(tailWire,4,row(A,@"a",@{@"context_uri":A,@"iteration":@"0",@"automix.mode":@"auto"}));
 NSDictionary *tailQueue=promotedQueueWitness(tailWire,C,@"q8",tail,3,401.0);
 NSDictionary *tailAdmission=SGAutoDJOrderedPromotedManualPairAdmission(tailQueue,tail,401.2,
     promotionProvenance(bQueue,b,bc,201.4,b,tail,400.5));
 CHECK([tailAdmission[@"allowed"]isEqual:@YES]&&[tailAdmission[@"manualSeedReturnIteration"]isEqual:@"1"]);
 CHECK(![SGAutoDJOrderedCurrentPairAdmission(tailQueue,tail,401.2)[@"allowed"]isEqual:@YES]);
 NSMutableDictionary *ambiguousReturn=[tailQueue mutableCopy];ambiguousReturn[@"previousTracks"]=@[];
 CHECK(!SGAutoDJOrderedManualSeedReturnIteration(ambiguousReturn,A,0));
 NSMutableDictionary *wrongReturn=[tailQueue mutableCopy];wrongReturn[@"nextTracks"]=@[tailQueue[@"nextTracks"][2],tailQueue[@"nextTracks"][1]];
 CHECK(!SGAutoDJOrderedManualSeedReturnIteration(wrongReturn,A,0));


 CHECK(![SGAutoDJOrderedPromotedManualPairAdmission(bQueue,b,201.2,nil)[@"allowed"]isEqual:@YES]);
 NSMutableDictionary *bad=[bProof mutableCopy];bad[@"priorPairAdmission"]=@{};
 CHECK(![SGAutoDJOrderedPromotedManualPairAdmission(bQueue,b,201.2,bad)[@"allowed"]isEqual:@YES]);
 bad=[bProof mutableCopy];NSMutableDictionary *badPromotion=[bad[@"naturalPromotion"]mutableCopy];badPromotion[@"promotedUID"]=@"forged-q";bad[@"naturalPromotion"]=badPromotion;
 CHECK(![SGAutoDJOrderedPromotedManualPairAdmission(bQueue,b,201.2,bad)[@"allowed"]isEqual:@YES]);
 bad=[bProof mutableCopy];badPromotion=[bad[@"naturalPromotion"]mutableCopy];badPromotion[@"toPlaybackID"]=@"unrelated-playback";bad[@"naturalPromotion"]=badPromotion;
 CHECK(![SGAutoDJOrderedPromotedManualPairAdmission(bQueue,b,201.2,bad)[@"allowed"]isEqual:@YES]);
 bad=[bProof mutableCopy];badPromotion=[bad[@"naturalPromotion"]mutableCopy];badPromotion[@"observedAt"]=@201.1;bad[@"naturalPromotion"]=badPromotion;
 CHECK(![SGAutoDJOrderedPromotedManualPairAdmission(bQueue,b,201.2,bad)[@"allowed"]isEqual:@YES]);
 NSMutableDictionary *wrongNextSnapshot=[b mutableCopy];wrongNextSnapshot[@"nextURI"]=DURI;
 CHECK(![SGAutoDJOrderedPromotedManualPairAdmission(bQueue,wrongNextSnapshot,201.2,bProof)[@"allowed"]isEqual:@YES]);
 bad=[bProof mutableCopy];bad[@"priorAdmissionAt"]=@101.1;
 CHECK(![SGAutoDJOrderedPromotedManualPairAdmission(bQueue,b,201.2,bad)[@"allowed"]isEqual:@YES]);
 NSDictionary *changedControl=[@{@"sessionID":@"sid",@"contextURI":A,@"playbackID":@"play-B",
     @"uri":B,@"uid":@"q7",@"nextURI":C,@"nextUID":@"q8",@"controlRevision":@5} copy];
 NSDictionary *changedQueue=promotedQueueWitness(promotedQueueWire(11,@[cNext],bCurrent),B,@"q7",changedControl,2,201.0);
 CHECK(![SGAutoDJOrderedPromotedManualPairAdmission(changedQueue,changedControl,201.2,bProof)[@"allowed"]isEqual:@YES]);
 CHECK(![SGAutoDJOrderedPromotedManualPairAdmission(bQueue,b,202.1,bProof)[@"allowed"]isEqual:@YES]);

 NSData *duplicateC=provided(track(C,@"q8",@{}),@"queue",@[],@[]);
 NSDictionary *duplicateQueue=promotedQueueWitness(promotedQueueWire(13,@[cNext,duplicateC],bCurrent),B,@"q7",b,2,201.0);
 CHECK(![SGAutoDJOrderedPromotedManualPairAdmission(duplicateQueue,b,201.2,bProof)[@"allowed"]isEqual:@YES]);
 NSData *sameSongNewOccurrence=provided(track(B,@"q8",@{}),@"queue",@[],@[]);
 NSDictionary *repeatQueue=promotedQueueWitness(promotedQueueWire(14,@[sameSongNewOccurrence],bCurrent),B,@"q7",b,2,201.0);
 NSDictionary *repeatSnapshot=promotedSnapshot(@"play-B",B,@"q7",B,@"q8");
 NSDictionary *repeat=SGAutoDJOrderedPromotedManualPairAdmission(repeatQueue,repeatSnapshot,201.2,bProof);
 CHECK([repeat[@"allowed"]isEqual:@YES]);
 NSData *wrongProvider=provided(track(C,@"q8",@{}),@"context",@[],@[]);
 NSDictionary *providerQueue=promotedQueueWitness(promotedQueueWire(15,@[wrongProvider],bCurrent),B,@"q7",b,2,201.0);
 CHECK(![SGAutoDJOrderedPromotedManualPairAdmission(providerQueue,b,201.2,bProof)[@"allowed"]isEqual:@YES]);
 NSData *transactionNext=provided(track(C,@"q8",@{@"vitrine.autodj.transaction":@"x"}),@"queue",@[],@[]);
 NSDictionary *transactionQueue=promotedQueueWitness(promotedQueueWire(16,@[transactionNext],bCurrent),B,@"q7",b,2,201.0);
 CHECK(![SGAutoDJOrderedPromotedManualPairAdmission(transactionQueue,b,201.2,bProof)[@"allowed"]isEqual:@YES]);
 NSData *conflictNext=provided(track(C,@"q8",@{@"automix.mode_unknown":@"conflict"}),@"queue",@[],@[]);
 NSDictionary *conflictQueue=promotedQueueWitness(promotedQueueWire(17,@[conflictNext],bCurrent),B,@"q7",b,2,201.0);
 CHECK(![SGAutoDJOrderedPromotedManualPairAdmission(conflictQueue,b,201.2,bProof)[@"allowed"]isEqual:@YES]);
 NSData *delimiter=row(@"spotify:delimiter",@"d",@{});
 NSDictionary *delimiterQueue=promotedQueueWitness(promotedQueueWire(18,@[delimiter,cNext],bCurrent),B,@"q7",b,2,201.0);
 CHECK(![SGAutoDJOrderedPromotedManualPairAdmission(delimiterQueue,b,201.2,bProof)[@"allowed"]isEqual:@YES]);
}
