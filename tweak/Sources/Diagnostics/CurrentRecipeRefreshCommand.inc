// Action-only command. The recipe and all authority inputs come from the trusted
// Main Runtime getter, never from the driver request.
namespace {
bool refreshCopyText(id value,size_t cap,std::string&out,bool empty=false){
 if(![value isKindOfClass:NSString.class]||[value length]>cap)return false;
 NSData*data=[value dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
 if(!data||data.length>cap||(!empty&&!data.length)||(data.length&&std::memchr(data.bytes,0,data.length)))return false;
 if(data.length)out.assign(static_cast<const char*>(data.bytes),data.length);else out.clear();return true;
}
bool refreshCopyMap(id value,RefreshMap&out){
 if(![value isKindOfClass:NSDictionary.class]||[value count]>4096)return false;
 size_t total=0;for(id key in value){std::string k,v;if(!refreshCopyText(key,1024,k)||!refreshCopyText(value[key],65536,v,true))return false;
  if(k.size()+v.size()>2*1024*1024-total)return false;total+=k.size()+v.size();if(!out.emplace(k,v).second)return false;}
 return true;
}
std::shared_ptr<const CurrentRefreshCandidate> refreshCandidate(id raw,bool restoration,bool legacyReceiptPending=false){
 if(![raw isKindOfClass:NSDictionary.class])return nullptr;
 // The action-only public diagnostic route can never carry runtime control
 // cleanup capability, even if a future getter starts returning that key.
 if(raw[@"controlChangeCleanup"]||raw[@"sourceEndProofOnly"])return nullptr;
 id enabled=raw[@"enabled"],revision=raw[@"controlRevision"];
 if(![enabled isKindOfClass:NSNumber.class]||CFGetTypeID((__bridge CFTypeRef)enabled)!=CFBooleanGetTypeID()||[enabled boolValue]==restoration||
    ![revision isKindOfClass:NSNumber.class]||CFGetTypeID((__bridge CFTypeRef)revision)==CFBooleanGetTypeID())return nullptr;
 const char*t=[revision objCType];if(!t||!std::strchr("QILqil",t[0])||t[1]||(std::strchr("qil",t[0])&&[revision longLongValue]<0))return nullptr;
 for(NSString*key in @[@"capturedAt",@"admissionExpiresAt"]){id v=raw[key];if(![v isKindOfClass:NSNumber.class]||CFGetTypeID((__bridge CFTypeRef)v)==CFBooleanGetTypeID())return nullptr;}
 auto c=std::make_shared<CurrentRefreshCandidate>();c->capturedAt=[raw[@"capturedAt"] doubleValue];c->admissionExpiresAt=[raw[@"admissionExpiresAt"] doubleValue];
 if(!sg_current_refresh_job::windowOpen(c->capturedAt,c->capturedAt,c->admissionExpiresAt))return nullptr;
 c->restoration=restoration;c->enabled=[enabled boolValue];c->control=[revision unsignedLongLongValue];
#if SG_DRIVER
 id consumedValue=raw[@"consumedModeExperiment"];
 if(consumedValue){if(![consumedValue isKindOfClass:NSNumber.class]||CFGetTypeID((__bridge CFTypeRef)consumedValue)!=CFBooleanGetTypeID())return nullptr;
  c->consumedModeExperiment=[consumedValue boolValue];}
#else
 if(raw[@"consumedModeExperiment"])return nullptr;
#endif
 if(!c->control||!refreshCopyText(raw[@"sessionID"],1024,c->sid)||!refreshCopyText(raw[@"contextURI"],1024,c->context)||
    !refreshCopyText(raw[@"playbackID"],1024,c->playback)||!refreshCopyText(raw[@"uri"],1024,c->uri)||!canonicalTrackURI(c->uri)||!refreshCopyText(raw[@"uid"],1024,c->uid)||
    !refreshCopyMap(raw[@"metadata"],c->metadata)||c->metadata.count("vitrine.autodj.transaction"))return nullptr;
 if(restoration){
  if(raw[@"nativeReceipt"]){if(!refreshReceiptIdentityFromDictionary(raw[@"nativeReceipt"],c->nativeReceipt))return nullptr;}
  else if(!legacyReceiptPending)return nullptr;
 }else{
  if(raw[@"nativeReceipt"])return nullptr;
  if(!refreshCopyText(raw[@"nextURI"],1024,c->nextURI)||!canonicalTrackURI(c->nextURI)||!refreshCopyText(raw[@"nextUID"],1024,c->nextUID)||
     !refreshCopyMap(raw[@"nextMetadata"],c->nextMetadata)||c->nextMetadata.count("vitrine.autodj.transaction")||!refreshCopyText(raw[@"recipe"],4096,c->recipe))return nullptr;
  id bytes=raw[@"recipeUTF8"];const auto recipe=c->metadata.find("automix.auto_transition_recipe");
  if(![bytes isKindOfClass:NSData.class]||[bytes length]!=c->recipe.size()||
     std::memcmp([bytes bytes],c->recipe.data(),c->recipe.size())||recipe==c->metadata.end()||recipe->second!=c->recipe)return nullptr;
#if SG_DRIVER
  const auto mode=c->metadata.find("automix.mode");
  if(c->consumedModeExperiment&&(mode!=c->metadata.end()||!c->metadata.count("automix.auto_transition_recipe")||
      c->metadata.count("vitrine.autodj.transaction")))return nullptr;
#endif
 }
 return c;
}
// This action-only legacy path obtains current metadata from Main, then binds
// its own Core-only receipt here. Driver parameters can never supply authority.
bool refreshBindLegacyReceipt(const std::shared_ptr<CurrentRefreshJob>&job){
 if(!job||!job->candidate)return false;
 if(!job->candidate->restoration||sg_current_refresh_receipt::valid(job->candidate->nativeReceipt))return true;
 const auto*owned=currentRefreshReceipt?currentRefreshReceipt.get():settledRefreshReceipt.get();
 if(!owned||!sg_current_refresh_receipt::valid(owned->identity))return false;
 auto bound=std::make_shared<CurrentRefreshCandidate>(*job->candidate);bound->nativeReceipt=owned->identity;
 job->candidate=std::move(bound);return true;
}
void refreshFinishJob(const std::shared_ptr<CurrentRefreshJob>&job){if(job)job->state.finish();refreshCommandPending.store(false,std::memory_order_release);commandBusy.store(false,std::memory_order_release);}
}
NSDictionary *SGNativeCurrentRecipeRefreshCommand(NSDictionary*params,NSString**error){
 if(error)*error=nil;
 if(params&&(![params isKindOfClass:NSDictionary.class]||params.count>1||(params.count&&!params[@"action"]))){if(error)*error=@"Only action is accepted";return nil;}
 id action=params[@"action"]?:@"status";
 if(![action isKindOfClass:NSString.class]||[action length]>8||![@[@"status",@"probe",@"refresh",@"restore"]containsObject:action]){if(error)*error=@"Use status, probe, refresh or restore";return nil;}
 if([action isEqual:@"status"])return refreshStatus();
 if(NSThread.isMainThread)return refreshAnswer(@"driver-must-run-off-main");
 const bool restoration=[action isEqual:@"restore"],probe=[action isEqual:@"probe"];
 if(commandBusy.exchange(true,std::memory_order_acq_rel))return refreshAnswer(@"probe-busy");
 refreshCommandPending.store(true,std::memory_order_release);
 std::shared_ptr<CurrentRefreshJob>job;bool submitted=false;
 @try{try{
  job=std::make_shared<CurrentRefreshJob>();job->probe=probe;
  if(!installHook()){refreshFinishJob(job);return refreshAnswer(@"native-image-or-scope-getter-unverified");}
  id<SGProvenanceScope>scope;SPTLocalPlaybackViewImpl*adapter;
  scope=SGAutoDJCachedContextReaderCachedScope();adapter=SGAutoDJCachedContextReaderCachedAdapter();
  if(!scope||!adapter){refreshFinishJob(job);return refreshAnswer(@"awaiting-native-scope-getter");}
  const Image image=mainImage();NSDictionary*failure=nil;id<SGProvenanceScheduler>scheduler=associatedScheduler(scope,image,&failure);
  if(failure||!methodMatches(scheduler,@selector(postBlock:),kPostBlock,image)||!methodMatches(scheduler,@selector(isOnSameThread),kSameThread,image)){
   refreshFinishJob(job);return refreshAnswer(@"core-scheduler-unverified");}
  if([scheduler isOnSameThread]){refreshFinishJob(job);return refreshAnswer(@"driver-must-not-block-core");}
  dispatch_semaphore_t mainDone=dispatch_semaphore_create(0);__block ProbeInput input;__block NSString*mainFailure=nil;
  dispatch_async(dispatch_get_main_queue(),^{@autoreleasepool{
   @try{try{
    if(job->state.queued()){
     NSString*why=nil;id raw=SGAutoDJDiagnosticCurrentRecipeRefreshInput(restoration,&why);
     auto candidate=refreshCandidate(raw,restoration,restoration);
     if(!candidate)mainFailure=why?:@"trusted-main-candidate-rejected";
     else if(job->state.queued()&&SGAutoDJControlEpochRead()==candidate->control){
      input.hasSession=input.hasTrack=input.hasExpectedContext=input.contextFlags=input.controllerFlags=true;
      input.expectedSession=candidate->sid;input.expectedContextURI=candidate->context;input.track.uri=candidate->uri;input.track.uid=candidate->uid;
      if(!mainPlaybackMatches(input))mainFailure=@"main-playback-identity-mismatch";
      else if(job->state.queued()&&SGAutoDJControlEpochRead()==candidate->control){input.controllerCurrentMatches=true;job->candidate=candidate;input.currentRefreshJob=job;}
     }else mainFailure=@"main-candidate-control-changed";
    }
   }catch(...){mainFailure=@"trusted-main-candidate-exception";}}
   @catch(__unused NSException*e){mainFailure=@"trusted-main-candidate-exception";}
   dispatch_semaphore_signal(mainDone);
  }});
  if(dispatch_semaphore_wait(mainDone,dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC))){job->state.cancelQueued();refreshJobTimeouts.fetch_add(1);refreshFinishJob(job);return refreshAnswer(@"main-candidate-timeout-cancelled");}
  if(mainFailure||!job->candidate){refreshFinishJob(job);return refreshAnswer(mainFailure?:@"trusted-main-candidate-unavailable");}
  dispatch_semaphore_t done=dispatch_semaphore_create(0);
  submitted=true;
  [scheduler postBlock:^{@autoreleasepool{
   @try{try{
    if(job->state.queued()&&refreshBindLegacyReceipt(job))job->result=inspectOnCore(adapter,scheduler,image,input);
    else if(job->state.queued()&&job->candidate&&job->candidate->restoration)
     job->result=refreshCleanupAnswer(*job->candidate,@"no-owned-refresh-receipt",@"deferred",false);
    else job->result=refreshAnswer(@"job-cancelled-before-core-proof");
   }catch(...){const bool admitted=job->state.phase.load()==sg_current_refresh_job::Admitted;if(admitted)refreshUnknownOutcomes.fetch_add(1);job->result=refreshAnswer(admitted?@"core-refresh-exception-outcome-unknown":@"core-refresh-proof-exception-no-call",admitted);}}
   @catch(__unused NSException*e){const bool admitted=job->state.phase.load()==sg_current_refresh_job::Admitted;if(admitted)refreshUnknownOutcomes.fetch_add(1);job->result=refreshAnswer(admitted?@"core-refresh-exception-outcome-unknown":@"core-refresh-proof-exception-no-call",admitted);}
   // Preserve admitted receipt identity on exceptions; normalize a known
   // read-only owner rejection into a deferred cleanup instead of success.
   if(job->candidate){const auto&candidate=*job->candidate;
    const bool admitted=job->state.phase.load()==sg_current_refresh_job::Admitted;
    if(candidate.restoration&&!job->result[@"cleanupOutcome"]){
     const bool matched=currentRefreshReceipt&&sg_current_refresh_receipt::matches(currentRefreshReceipt->identity,candidate.nativeReceipt);
     job->result=refreshCleanupAnswer(candidate,job->result[@"reason"]?:@"core-refresh-no-result",admitted?@"unknown":@"deferred",matched,admitted);
    }else if(admitted&&!candidate.restoration)job->result=refreshWithModes(job->result,candidate,nil,nil);
   }
   refreshFinishJob(job);dispatch_semaphore_signal(done);
  }}];
  if(dispatch_semaphore_wait(done,dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC))){
   const bool cancelled=job->state.cancelQueued();refreshJobTimeouts.fetch_add(1);
   // Busy remains owned by the queued/running Core callback until completion.
   return cancelled?refreshAnswer(@"core-job-timeout-cancelled-before-admission"):refreshUnknownAnswer(@"core-job-timeout-acceptance-unknown");
  }
  NSMutableDictionary*answer=[(job->result?:refreshAnswer(@"core-refresh-no-result"))mutableCopy];answer[@"pending"]=@(refreshCommandPending.load());return answer;
 }catch(...){if(!submitted)refreshFinishJob(job);else job->state.cancelQueued();return submitted?refreshUnknownAnswer(@"refresh-command-exception-outcome-unknown"):refreshAnswer(@"refresh-command-exception-before-submission");}}
 @catch(__unused NSException*e){if(!submitted)refreshFinishJob(job);else job->state.cancelQueued();return submitted?refreshUnknownAnswer(@"refresh-command-exception-outcome-unknown"):refreshAnswer(@"refresh-command-exception-before-submission");}
}
