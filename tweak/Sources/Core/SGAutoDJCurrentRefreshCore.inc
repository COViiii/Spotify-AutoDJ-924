// Existing anonymous namespace; only invoked by the fresh held-owner Core route.
bool refreshVM(uintptr_t p,void*out,size_t n) noexcept {
 if(!p||!out||!n||n>36||p>UINTPTR_MAX-n)return false;vm_size_t copied=0;
 return vm_read_overwrite(mach_task_self(),p,n,reinterpret_cast<vm_address_t>(out),&copied)==KERN_SUCCESS&&copied==n;
}
struct RefreshReader {
 size_t bytes=0;
 bool read(uintptr_t p,void*out,size_t n){const size_t cap=2*1024*1024+4096*48+16;
  if(n>cap-bytes)return false;bytes+=n;return refreshVM(p,out,n);}
 bool text(uintptr_t p,const std::string&expected,size_t cap,bool*known=nullptr){
  if(known)*known=false;
  if(p%8||expected.size()>cap)return false;uint8_t h[24];if(!read(p,h,24))return false;
  uint64_t n=h[23];uintptr_t data=p;
  if(h[23]&0x80){std::memcpy(&data,h,8);std::memcpy(&n,h+8,8);}else if(n>22)return false;
  if(n>cap||(n&&(!data||data>UINTPTR_MAX-n)))return false;
  if(n!=expected.size()){if(known)*known=true;return false;}
  for(size_t i=0;i<n;){char b[36];size_t m=static_cast<size_t>(n-i);if(m>36)m=36;
   if(!read(data+i,b,m))return false;
   if(std::memcmp(b,expected.data()+i,m)){if(known)*known=true;return false;}i+=m;}if(known)*known=true;return true;
 }
};
bool refreshMapMatches(uintptr_t source,const RefreshMap&m){
 if(!source||source%8||source>UINTPTR_MAX-0x40||m.size()>4096)return false;
 RefreshReader r;uint64_t h[2]={};if(!r.read(source+0x30,h,16)||h[1]!=m.size())return false;
 const uintptr_t begin=h[0];const uint64_t count=h[1];
 if(count&&(!begin||begin%8||count>(UINTPTR_MAX-begin)/48))return false;
 size_t i=0;for(const auto&kv:m){const uintptr_t row=begin+i*48;
  if(!r.text(row,kv.first,1024)||!r.text(row+24,kv.second,65536))return false;++i;}return true;
}
// Conservative first-forward-record subset, NOT a claim about native selection.
bool refreshProposedNextMatches(uintptr_t session,const CurrentRefreshCandidate&c,uintptr_t*matchedSource=nullptr){
 if(matchedSource)*matchedSource=0;
 const auto layout=sg_autodj_profile::processSessionLayout();
 if(session>UINTPTR_MAX-0x18-layout.forwardDequeInState-0x30)return false;
 const uintptr_t deque=session+0x18+layout.forwardDequeInState;RefreshReader r;uint64_t count=0,start=0;uintptr_t map=0,block=0;
 if(!r.read(deque+0x28,&count,8)||!r.read(deque+0x20,&start,8)||!r.read(deque+8,&map,8)||
    !count||count>256||start>65535||!map||map%8||map>UINTPTR_MAX-(start>>4)*8)return false;
 if(!r.read(map+(start>>4)*8,&block,8)||!block||block%8)return false;
 const size_t offset=(start&15)*layout.sourceStride;if(block>UINTPTR_MAX-offset-layout.sourceStride)return false;
 const uintptr_t source=block+offset;uint64_t removed=0,blocked=0;
 const bool identity=r.text(source,c.nextURI,1024)&&r.text(source+0x18,c.nextUID,1024)&&
  r.read(source+0x70,&removed,8)&&removed==0&&r.read(source+0x88,&blocked,8)&&blocked==0;
 if(!identity)return false;if(matchedSource)*matchedSource=source;return refreshMapMatches(source,c.nextMetadata);
}
// Owned bytes only. Addresses are equality tokens, never saved read authorities.
struct RefreshNextWitness {
 CurrentRefreshCandidate binding;RefreshMap nativeMap;
 uintptr_t sessionEqualityOnly=0,controllerEqualityOnly=0;
 double capturedAt=0,expiresAt=0;
};
std::unique_ptr<RefreshNextWitness> refreshNextWitness; // Core only
bool refreshReadText(RefreshReader&r,uintptr_t p,size_t cap,std::string&out){
 if(p%8||p>UINTPTR_MAX-24)return false;uint8_t h[24];if(!r.read(p,h,24))return false;
 uint64_t n=h[23];uintptr_t data=p;
 if(h[23]&0x80){std::memcpy(&data,h,8);std::memcpy(&n,h+8,8);}else if(n>22)return false;
 if(n>cap||(n&&(!data||data>UINTPTR_MAX-n)))return false;
 out.resize(n);for(size_t i=0;i<n;){size_t m=std::min<size_t>(36,n-i);if(!r.read(data+i,&out[i],m))return false;i+=m;}
 if(out.find('\0')!=std::string::npos)return false;
 return [[NSString alloc]initWithBytes:out.data() length:out.size() encoding:NSUTF8StringEncoding]!=nil;
}
bool refreshCopyNativeMap(uintptr_t source,RefreshMap&out){
 out.clear();if(!source||source%8||source>UINTPTR_MAX-0x40)return false;
 RefreshReader r;uint64_t h[2];if(!r.read(source+0x30,h,16)||h[1]>4096)return false;
 uintptr_t begin=h[0];if(h[1]&&(!begin||begin%8||h[1]>(UINTPTR_MAX-begin)/48))return false;
 RefreshMap copy;size_t total=0;std::string prior;
 for(size_t i=0;i<h[1];++i){std::string k,v;
  if(!refreshReadText(r,begin+i*48,1024,k)||k.empty()||!refreshReadText(r,begin+i*48+24,65536,v)||
     (i&&!(prior<k))||k.size()+v.size()>2*1024*1024-total)return false;
  total+=k.size()+v.size();prior=k;copy.emplace(std::move(k),std::move(v));
 }
 // Independently recheck the complete copy before retaining it.
 if(!refreshMapMatches(source,copy))return false;out=std::move(copy);return true;
}
// Current-source OFF cleanup must restore from the map actually held by Core.
// Main's complete projection remains useful for the owned recipe/mode/speed
// guards, but its renamed album/canvas keys are not the native map operand.
// Copy, then recheck the whole native map before allowing the call; publication
// continues to require exact equality with its submitted complete map.
bool refreshCurrentMapOperand(uintptr_t source,const RefreshMap&submitted,bool cleanup,RefreshMap&operand,
                              bool allowCanvasProjection=false,bool*canvasProjectionAccepted=nullptr){
 operand.clear();
 if(canvasProjectionAccepted)*canvasProjectionAccepted=false;
 if(!cleanup){
  if(submitted.count("vitrine.autodj.transaction"))return false;
  if(refreshMapMatches(source,submitted)){operand=submitted;return true;}
  if(!allowCanvasProjection)return false;
  // SPTPlayerTrack's display projection may include Canvas fields which are
  // absent from the held native source map. Admit only the exact observed
  // projection-only keys; every native key/value must still match, and the
  // native copy is independently rechecked before it becomes the operand.
  static const std::set<std::string> projectionOnlyCanvasKeys={
   "canvas.artist.avatar","canvas.artist.name","canvas.artist.uri","canvas.canvasUri",
   "canvas.entityUri","canvas.explicit","canvas.fileId","canvas.id","canvas.type",
   "canvas.uploadedBy","canvas.url"};
  RefreshMap held;if(!refreshCopyNativeMap(source,held)||held.count("vitrine.autodj.transaction"))return false;
  size_t omitted=0;
  for(const auto&kv:held){auto it=submitted.find(kv.first);if(it==submitted.end()||it->second!=kv.second)return false;}
  for(const auto&kv:submitted){if(held.find(kv.first)!=held.end())continue;
   if(!projectionOnlyCanvasKeys.count(kv.first))return false;++omitted;}
  if(!omitted||held.size()+omitted!=submitted.size()||!refreshMapMatches(source,held))return false;
  operand=std::move(held);if(canvasProjectionAccepted)*canvasProjectionAccepted=true;return true;
 }
 RefreshMap held;if(!refreshCopyNativeMap(source,held)||held.count("vitrine.autodj.transaction")||
    !refreshMapMatches(source,held))return false;
 operand=std::move(held);return true;
}
bool refreshExplicitManualMarker(const RefreshMap &metadata){
 const auto manual=metadata.find("manually_queued"), queued=metadata.find("is_queued");
 return manual!=metadata.end()&&manual->second=="true"&&(queued==metadata.end()||queued->second=="true");
}
bool refreshManualReturnMatches(const CurrentRefreshCandidate &c,const RefreshMap &incoming){
 if(!refreshExplicitManualMarker(c.metadata)||c.context.compare(0,8,"spotify:"))return false;
 const auto origin=incoming.find("context_uri"), autoplay=incoming.find("autoplay.is_autoplay");
 if(origin==incoming.end())return false;
 if(autoplay!=incoming.end()&&autoplay->second=="true"){
  NSString *station=[[NSString alloc] initWithBytes:origin->second.data() length:origin->second.size() encoding:NSUTF8StringEncoding];
  NSString *context=[[NSString alloc] initWithBytes:c.context.data() length:c.context.size() encoding:NSUTF8StringEncoding];
  if(!c.recommendationSeedTrack.empty())
   return SGAutoDJContextIsCatalogue(SGAutoDJContextKindForURI(context))&&
      SGAutoDJAutoplayStationMatchesContext(station,@(c.recommendationSeedTrack.c_str()));
  return SGAutoDJRecommendationOriginMatchesSource(station,context);
 }
 return c.recommendationSeedTrack.empty()&&c.context.compare(0,14,"spotify:track:")==0&&c.nextURI==c.context&&origin->second==c.context&&
     (autoplay==incoming.end()||autoplay->second=="false");
}
bool refreshCatalogueRecommendationMatches(const CurrentRefreshCandidate &c,const RefreshMap &incoming){
 const auto currentOrigin=c.metadata.find("context_uri"), nextOrigin=incoming.find("context_uri"),
            selectedOrigin=c.nextMetadata.find("context_uri"), autoplay=incoming.find("autoplay.is_autoplay");
 if(c.uri==c.nextURI||currentOrigin==c.metadata.end()||nextOrigin==incoming.end()||
    selectedOrigin==c.nextMetadata.end()||selectedOrigin->second!=nextOrigin->second||
    autoplay==incoming.end()||autoplay->second!="true")return false;
 return SGAutoDJCatalogueRecommendationMatches(@(c.context.c_str()),@(c.uri.c_str()),
            @(currentOrigin->second.c_str()),@(nextOrigin->second.c_str()));
}
bool refreshNextBindingMatches(const CurrentRefreshCandidate&a,const CurrentRefreshCandidate&b){
 return a.sid==b.sid&&a.context==b.context&&a.playback==b.playback&&a.uri==b.uri&&a.uid==b.uid&&
  a.nextURI==b.nextURI&&a.nextUID==b.nextUID&&a.control==b.control&&a.recipe==b.recipe&&
  a.metadata==b.metadata&&a.nextMetadata==b.nextMetadata&&
  a.catalogueIncomingAlreadyAuto==b.catalogueIncomingAlreadyAuto&&a.manualIncomingAlreadyAuto==b.manualIncomingAlreadyAuto&&
  a.manualReturnIncomingAlreadyAuto==b.manualReturnIncomingAlreadyAuto&&a.recommendationSeedTrack==b.recommendationSeedTrack&&
  a.catalogueRecommendationIncomingAlreadyAuto==b.catalogueRecommendationIncomingAlreadyAuto&&!a.restoration&&!b.restoration;
}
// 1: previously captured independent witness matches; 0: capture-only; -1: reject.
int refreshNextWitnessCheck(uintptr_t session,uintptr_t controller,uintptr_t source,const CurrentRefreshCandidate&c,double now){
 if(!source||c.restoration||!sg_current_refresh_job::windowOpen(now,c.capturedAt,c.admissionExpiresAt)){
  refreshNextWitness.reset();return -1;
 }
 if(refreshNextWitness){const auto&w=*refreshNextWitness;
  const bool same=w.sessionEqualityOnly==session&&w.controllerEqualityOnly==controller&&refreshNextBindingMatches(w.binding,c);
  const bool fresh=std::isfinite(now)&&now>=w.capturedAt&&now<w.expiresAt&&now-w.capturedAt<=1;
  if(same&&fresh){if(refreshMapMatches(source,w.nativeMap))return 1;refreshNextWitness.reset();return -1;}
  refreshNextWitness.reset(); // Expired/changed witnesses can only be captured anew.
 }
 RefreshMap map;if(!refreshCopyNativeMap(source,map)||map.count("vitrine.autodj.transaction"))return -1;
 const auto mode=map.find("automix.mode");
 if(c.manualIncomingAlreadyAuto&&!refreshExplicitManualMarker(map))return -1;
 if(c.manualReturnIncomingAlreadyAuto&&!refreshManualReturnMatches(c,map))return -1;
 if(c.catalogueRecommendationIncomingAlreadyAuto&&!refreshCatalogueRecommendationMatches(c,map))return -1;
 if(c.catalogueIncomingAlreadyAuto||c.manualIncomingAlreadyAuto||c.manualReturnIncomingAlreadyAuto||
    c.catalogueRecommendationIncomingAlreadyAuto){
  if(mode==map.end()||mode->second!="auto")return -1;
 }else if(mode!=map.end())return -1;
 for(const auto&kv:map){const auto&k=kv.first;
  if(k=="automix.mode")continue;
  if(k.compare(0,12,"automix.mode")==0||k=="fade_in_mode"||k=="fade_out_mode"||
     (k.size()>=13&&k.compare(k.size()-13,13,".fade_in_mode")==0)||
     (k.size()>=14&&k.compare(k.size()-14,14,".fade_out_mode")==0))return -1;
 }
 auto w=std::make_unique<RefreshNextWitness>();w->binding=c;w->nativeMap=std::move(map);
 w->sessionEqualityOnly=session;w->controllerEqualityOnly=controller;w->capturedAt=now;
 w->expiresAt=std::min(now+1,c.admissionExpiresAt);refreshNextWitness=std::move(w);return 0;
}
// Bounded diagnostic key names only; no metadata values leave this helper.
void refreshOwnedMapDiagnostics(NSMutableDictionary*d,const RefreshMap&expected,const RefreshMap&native,
                                NSString*expectedOrigin,NSString*nativeOrigin){
 d[@"expectedMetadataOrigin"]=expectedOrigin;d[@"nativeMetadataOrigin"]=nativeOrigin;
 d[@"expectedMetadataCount"]=@(expected.size());d[@"nativeMetadataCount"]=@(native.size());
 d[@"nativeMetadataCopyReadable"]=@YES;d[@"metadataMapsEqual"]=@(expected==native);
 NSMutableArray*keys=[NSMutableArray array];size_t missing=0,added=0,changed=0;
 const auto append=[&](const std::string&key){
  if(keys.count>=32||key.size()>128)return;
  NSString*name=[[NSString alloc]initWithBytes:key.data() length:key.size() encoding:NSUTF8StringEncoding];
  if(name)[keys addObject:name];
 };
 // Merge complete maps by key. A native-only key in the middle must not shift
 // every later row into a false mismatch, or hide a missing submitted key.
 auto a=expected.begin(),b=native.begin();
 while(a!=expected.end()||b!=native.end()){
  if(b==native.end()||(a!=expected.end()&&a->first<b->first)){++missing;append(a->first);++a;}
  else if(a==expected.end()||b->first<a->first){++added;append(b->first);++b;}
  else{if(a->second!=b->second){++changed;append(a->first);}++a;++b;}
 }
 const size_t total=missing+added+changed;
 d[@"metadataMismatchKeyNames"]=keys;d[@"metadataMismatchKeyCount"]=@(total);
 d[@"metadataMissingFromNativeKeyCount"]=@(missing);d[@"metadataAddedInNativeKeyCount"]=@(added);
 d[@"metadataChangedValueKeyCount"]=@(changed);d[@"metadataMismatchKeyNamesOmittedCount"]=@(total-keys.count);
 d[@"metadataMismatchKeyNamesTruncated"]=@(total!=keys.count);
}
void refreshMapDiagnostics(NSMutableDictionary*d,uintptr_t source,const RefreshMap&m,
                           NSString*expectedOrigin=@"submitted-current-candidate.metadata",
                           NSString*nativeOrigin=@"held-core.session.actual-current-source.metadata"){
 d[@"expectedMetadataOrigin"]=expectedOrigin;d[@"nativeMetadataOrigin"]=nativeOrigin;
 d[@"nativeMetadataReader"]=@"refreshCopyNativeMap";d[@"expectedMetadataCount"]=@(m.size());
 RefreshMap native;const bool copied=refreshCopyNativeMap(source,native);
 d[@"nativeMetadataCopyReadable"]=@(copied);
 if(copied)refreshOwnedMapDiagnostics(d,m,native,expectedOrigin,nativeOrigin);
}
void refreshFlagDiagnostics(NSMutableDictionary*d,uintptr_t controller){
 uint8_t a=0,b=0,backend=0;uint32_t overrideValue=0;
 const bool known=refreshVM(controller+0x6A8,&a,1)&&refreshVM(controller+0x6A9,&b,1)&&refreshVM(controller+0x670,&backend,1)&&refreshVM(controller+0x798,&overrideValue,4);
 d[@"preNativeFlagsReadable"]=@(known);if(known){d[@"pre6A8"]=@(a);d[@"pre6A9"]=@(b);d[@"preBackendFlag"]=@(backend);d[@"preOverride"]=@(overrideValue);}
}
sg_current_refresh_draft::Text refreshField(const RefreshMap&m,const char*key){
 const auto it=m.find(key);if(it==m.end())return {};
 return {true,it->second.data(),it->second.size()};
}
bool refreshReceiptIdentityFromDictionary(id raw,sg_current_refresh_receipt::Identity&out){
 if(![raw isKindOfClass:NSDictionary.class]||[raw count]!=7)return false;
 sg_current_refresh_receipt::Identity value;
 const auto copyText=[&](NSString*key,std::string&target){id text=raw[key];
  if(![text isKindOfClass:NSString.class]||![text length]||[text length]>1024)return false;
  NSData*bytes=[text dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
  if(!bytes.length||bytes.length>1024||std::memchr(bytes.bytes,0,bytes.length))return false;
  target.assign(static_cast<const char*>(bytes.bytes),bytes.length);return true;};
 id revision=raw[@"controlRevision"];
 if(![revision isKindOfClass:NSNumber.class]||CFGetTypeID((__bridge CFTypeRef)revision)==CFBooleanGetTypeID())return false;
 const char*type=[revision objCType];
 if(!type||!std::strchr("QILqil",type[0])||type[1]||(std::strchr("qil",type[0])&&[revision longLongValue]<0))return false;
 value.controlRevision=[revision unsignedLongLongValue];
 if(!copyText(@"token",value.token)||!copyText(@"sessionID",value.sessionID)||!copyText(@"contextURI",value.contextURI)||
    !copyText(@"playbackID",value.playbackID)||!copyText(@"uri",value.uri)||!copyText(@"uid",value.uid)||
    !sg_current_refresh_receipt::valid(value))return false;
 out=std::move(value);return true;
}
NSDictionary *refreshReceiptIdentityDictionary(const sg_current_refresh_receipt::Identity&value){
 if(!sg_current_refresh_receipt::valid(value))return nil;
 return @{@"token":@(value.token.c_str()),@"sessionID":@(value.sessionID.c_str()),@"contextURI":@(value.contextURI.c_str()),
  @"playbackID":@(value.playbackID.c_str()),@"uri":@(value.uri.c_str()),@"uid":@(value.uid.c_str()),@"controlRevision":@(value.controlRevision)};
}
sg_current_refresh_receipt::Identity refreshCandidateIdentity(const CurrentRefreshCandidate&c,const std::string&token={}){
 sg_current_refresh_receipt::Identity value;value.token=token;value.sessionID=c.sid;value.contextURI=c.context;
 value.playbackID=c.playback;value.uri=c.uri;value.uid=c.uid;value.controlRevision=c.control;return value;
}
NSDictionary *refreshCurrentIdentity(const CurrentRefreshCandidate&c){
 return @{@"sessionID":@(c.sid.c_str()),@"contextURI":@(c.context.c_str()),@"playbackID":@(c.playback.c_str()),
  @"uri":@(c.uri.c_str()),@"uid":@(c.uid.c_str()),@"controlRevision":@(c.control)};
}
struct RefreshControllerReadScope { const Image*image;uintptr_t controller; };
bool refreshControllerWitnessRead(uintptr_t address,void*output,size_t count,void*opaque)noexcept{
 if(!opaque||!output||!count||count>8)return false;
 const auto&s=*static_cast<const RefreshControllerReadScope*>(opaque);
 if(!s.image||!s.image->verified||!s.controller||s.controller>UINTPTR_MAX-0x6AC)return false;
 // Exact scalar allowlist shared with the read-only provenance witness.
 bool allowed=address>=s.controller&&sg_controller_witness::scalarReadAllowed(address-s.controller,count);
 const auto &ad=s.image->addr();
 const uintptr_t table=s.image->address(ad.controller);
 for(uintptr_t offset:{uintptr_t(0x38),uintptr_t(0xC0),uintptr_t(0x88)})
  if(address==table+offset&&count==8&&s.image->contains(address,count,false))allowed=true;
 for(uintptr_t entry:{ad.controllerUpdate38,ad.controllerSourceC0,ad.controllerConfig88})
  if(address==s.image->address(entry)&&count==8&&s.image->contains(address,count,true))allowed=true;
 if(!allowed||!refreshVM(address,output,count))return false;
 if(count==8&&(address==table+0x38||address==table+0xC0)){
  uintptr_t entry=0;std::memcpy(&entry,output,8);entry=unwrapCalculator(table,entry);std::memcpy(output,&entry,8);
 }
 return true;
}
NSDictionary *refreshControllerModes(const Image&image,uintptr_t controller,const CurrentRefreshCandidate&c,bool occurrenceBound){
 sg_controller_witness::Proof proof;proof.imageBase=image.base;std::memcpy(proof.uuid,image.uuid,16);
 proof.coreOwnerHeld=true;proof.expectedSessionMatches=occurrenceBound;
 RefreshControllerReadScope scope{&image,controller};
 const auto observed=sg_controller_witness::captureForOccurrence(proof,controller,refreshControllerWitnessRead,&scope,
  occurrenceBound,c.control,SGAutoDJControlEpochRead);
 NSMutableDictionary*d=[refreshCurrentIdentity(c)mutableCopy];
 d[@"readOnly"]=@YES;d[@"rendererVerified"]=@NO;d[@"available"]=@(observed.available);
 d[@"sourceOccurrenceBound"]=@(observed.occurrenceBound);d[@"controlMatches"]=@(observed.controlMatches);
 if(!observed.available)return [d copy];
 const auto&v=observed.values;d[@"automixSettingKnown"]=@(v.automixSettingKnown);
 if(v.automixSettingKnown)d[@"automixSetting"]=@(v.automixSetting);
 d[@"rawQueueAdmissionFlagKnown"]=@(v.rawQueueAdmissionFlag.known);
 if(v.rawQueueAdmissionFlag.known)d[@"rawQueueAdmissionFlag"]=@(v.rawQueueAdmissionFlag.value);
 d[@"rawAutoplayAdmissionFlagKnown"]=@(v.rawAutoplayAdmissionFlag.known);
 if(v.rawAutoplayAdmissionFlag.known)d[@"rawAutoplayAdmissionFlag"]=@(v.rawAutoplayAdmissionFlag.value);
 const sg_controller_witness::Mode modes[]={v.general,v.fadeIn,v.fadeOut};
 NSArray*names=@[@"generalMode",@"fadeInMode",@"fadeOutMode"];
 for(size_t i=0;i<3;++i){NSMutableDictionary*m=[@{@"known":@(modes[i].known)}mutableCopy];
  if(modes[i].known){m[@"tag"]=@(modes[i].tag);m[@"unset"]=@(modes[i].tag==0);m[@"auto"]=@(modes[i].tag==15);}
  d[names[i]]=m;
 }
 d[@"autoRecipeKnown"]=@(v.autoRecipe.known);if(v.autoRecipe.known)d[@"autoRecipeNonempty"]=@(v.autoRecipe.nonempty);
 d[@"backendAutoTransitionKnown"]=@(v.backendAutoTransition.known);
 if(v.backendAutoTransition.known)d[@"backendAutoTransitionNonempty"]=@(v.backendAutoTransition.nonempty);
 return [d copy];
}
NSDictionary *refreshStatus(){return @{@"diagnosticOnly":@YES,@"pending":@(refreshCommandPending.load()),
 @"receiptActive":@(refreshReceiptActive.load()),@"receiptUnknown":@(refreshReceiptUnknown.load()),
 @"receiptApplied":@(refreshReceiptApplied.load()),@"attempts":@(refreshAttempts.load()),
 @"completedNativeCalls":@(refreshCompletions.load()),@"restorations":@(refreshRestorations.load()),
 @"unknownOutcomes":@(refreshUnknownOutcomes.load()),@"terminalSourceEndedReceipts":@(refreshEndedReceipts.load()),@"commandTimeouts":@(refreshJobTimeouts.load()),
 @"rendererVerified":@NO,@"fullProfileBytesIndependentlyVerified":@NO};}
NSDictionary *refreshAnswer(NSString*reason,BOOL invoked=NO,BOOL completed=NO,BOOL restored=NO){
 NSMutableDictionary*d=[refreshStatus()mutableCopy];d[@"reason"]=reason;d[@"invoked"]=@(invoked);
 d[@"readOnly"]=@(!invoked);d[@"observedNativeSelectedUIDBound"]=@NO;d[@"rendererVerified"]=@NO;d[@"originalNativeRefreshCompleted"]=@(completed);
 d[@"protectedRecipeRestoredVerified"]=@(restored);
 return d;
}
NSDictionary *refreshCleanupAnswer(const CurrentRefreshCandidate&c,NSString*reason,NSString*outcome,bool matched,
 BOOL invoked=NO,BOOL completed=NO,BOOL restored=NO,BOOL retryAllowed=YES){
 NSMutableDictionary*d=[refreshAnswer(reason,invoked,completed,restored)mutableCopy];
 [d addEntriesFromDictionary:refreshCurrentIdentity(c)];
 NSDictionary*identity=refreshReceiptIdentityDictionary(c.nativeReceipt);if(identity)d[@"nativeReceipt"]=identity;
 const bool epochBound=c.restoration&&c.control&&SGAutoDJControlEpochRead()==c.control;
 const bool offShape=!c.enabled&&!c.controlChangeCleanup&&!c.sourceEndProofOnly;
 const bool typedShape=c.enabled&&c.controlChangeCleanup&&!c.sourceEndProofOnly&&
  c.nativeReceipt.controlRevision&&c.nativeReceipt.controlRevision!=c.control;
 const bool sourceEndShape=c.enabled&&c.sourceEndProofOnly&&!c.controlChangeCleanup&&
  c.nativeReceipt.controlRevision&&c.nativeReceipt.controlRevision==c.control;
 const bool controlChangeBound=epochBound&&typedShape;
 const bool sourceEndProofBound=epochBound&&sourceEndShape;
 d[@"restorationAdmissionBound"]=@(epochBound&&(offShape||controlChangeBound||sourceEndProofBound));
 d[@"offAdmissionBound"]=@(epochBound&&offShape);
 d[@"controlChangeAdmissionBound"]=@(controlChangeBound);
 d[@"sourceEndProofAdmissionBound"]=@(sourceEndProofBound);
 d[@"receiptIdentityVerified"]=@(matched);d[@"cleanupOutcome"]=outcome;
 d[@"acceptanceUnknown"]=@([outcome isEqual:@"unknown"]);
 d[@"retryAllowed"]=@([outcome isEqual:@"deferred"]&&retryAllowed);
 return [d copy];
}
NSDictionary *refreshWithModes(NSDictionary*answer,const CurrentRefreshCandidate&c,NSDictionary*before,NSDictionary*after,
                               bool canvasProjectionAccepted=false){
 NSMutableDictionary*d=[answer mutableCopy];[d addEntriesFromDictionary:refreshCurrentIdentity(c)];
 if(!c.restoration&&currentRefreshReceipt){const auto&r=currentRefreshReceipt->identity;
  NSDictionary*identity=refreshReceiptIdentityDictionary(r);if(identity)d[@"nativeReceipt"]=identity;
  d[@"receiptIdentityVerified"]=@(sg_current_refresh_receipt::matches(r,refreshCandidateIdentity(c,r.token)));}
 if(before)d[@"cachedControllerBeforeRefresh"]=before;if(after)d[@"cachedControllerAfterRefresh"]=after;
 if(canvasProjectionAccepted){d[@"currentCanvasProjectionFieldsAccepted"]=@YES;d[@"currentCanvasProjectionFieldCount"]=@11;}
 return [d copy];
}
[[maybe_unused]] NSDictionary *refreshUnknownAnswer(NSString*reason){NSMutableDictionary*d=[refreshAnswer(reason)mutableCopy];
 d[@"readOnly"]=@NO;d[@"acceptanceUnknown"]=@YES;d[@"invocationKnown"]=@NO;return d;}
void refreshReceiptPublishFlags(){refreshReceiptActive.store(currentRefreshReceipt!=nullptr,std::memory_order_release);
 refreshReceiptUnknown.store(currentRefreshReceipt&&currentRefreshReceipt->unknown,std::memory_order_release);
 refreshReceiptApplied.store(currentRefreshReceipt&&currentRefreshReceipt->applied,std::memory_order_release);}
bool refreshLayout(const Image&image,uintptr_t session,uintptr_t table,uintptr_t controller,uintptr_t&original){
 const auto &ad=image.addr();const auto layout=image.layout();
 if(session>UINTPTR_MAX-(layout.publisherOffset+0x20)||controller>UINTPTR_MAX-0x79C||!image.contains(table,0xC8,false))return false;
 const uintptr_t offs[2]={0xB8,0xC0},entries[2]={ad.sessionSlotB8,ad.sessionSlotC0};
 const uint32_t code[2][3]={{0x91006000,0xD65F03C0,0},{ad.sessionSlotC0Code[0],ad.sessionSlotC0Code[1],ad.sessionSlotC0Code[2]}};const size_t sizes[2]={8,12};
 for(size_t i=0;i<2;++i){uintptr_t entry=0;std::memcpy(&entry,reinterpret_cast<const void*>(table+offs[i]),8);
  if(entry!=image.address(entries[i])||!image.contains(entry,sizes[i],true)||std::memcmp(reinterpret_cast<const void*>(entry),code[i],sizes[i]))return false;}
 uintptr_t vt=0,entry=0;if(!refreshVM(controller,&vt,8)||vt!=image.address(ad.controller)||!image.contains(vt+0xC0,8,false)||!refreshVM(vt+0xC0,&entry,8))return false;
 original=unwrapCalculator(vt,entry);
 const uint32_t prefix[4]={0xD102C3FF,0xA9075FF8,0xA90857F6,0xA9094FF4};
 return original==image.address(ad.controllerSourceC0)&&image.contains(original,sizeof(prefix),true)&&!std::memcmp(reinterpret_cast<const void*>(original),prefix,sizeof(prefix));
}
// A terminal result is fresh evidence, not permanent permission. Retaining only
// its immutable receipt allows re-observation after a Core-to-Main identity race.
void refreshRetireReceipt(){
 if(currentRefreshReceipt)settledRefreshReceipt=std::move(currentRefreshReceipt);
 refreshReceiptPublishFlags();
}
bool refreshEndedCurrentSourceBound(uintptr_t session,const CurrentRefreshCandidate&c){
 const auto layout=sg_autodj_profile::processSessionLayout();
 if(!session||session%8||session>UINTPTR_MAX-(layout.sessionIDOffset+0x18))return false;
 RefreshReader rr;uint8_t present=0;const uintptr_t source=session+layout.currentSourceOffset;
 return refreshVM(session+layout.currentPresentOffset,&present,1)&&present==1&&
  rr.text(session+layout.sessionIDOffset,c.sid,1024)&&rr.text(session+layout.contextOffset,c.context,1024)&&
  rr.text(source,c.uri,1024)&&rr.text(source+0x18,c.uid,1024);
}
NSDictionary *refreshEndedCleanup(const CurrentRefreshCandidate&c,const CurrentRefreshReceipt&r,
                                  uintptr_t session,uintptr_t controller){
 RefreshReader rr;bool uriCacheKnown=false;
 const uintptr_t source=session+0x4D8;
 sg_current_refresh_receipt::EndedEvidence e;e.receiptApplied=r.applied;e.receiptUnknown=r.unknown;
 const bool receiptMatched=sg_current_refresh_receipt::matches(r.identity,c.nativeReceipt);
 // The backend bound this exact restoration action to the actual master state.
 // OFF restoration is unconditional. ON restoration needs typed control
 // authority at a distinct epoch; sourceEndProofOnly is read-only and is
 // admitted only for an unchanged epoch plus an independently changed source.
 const bool offCleanupShape=!c.enabled&&!c.controlChangeCleanup&&!c.sourceEndProofOnly;
 const bool typedControlShape=c.enabled&&c.controlChangeCleanup&&!c.sourceEndProofOnly&&
  c.nativeReceipt.controlRevision&&c.nativeReceipt.controlRevision!=c.control;
 const bool sourceEndShape=c.enabled&&c.sourceEndProofOnly&&!c.controlChangeCleanup&&
  c.nativeReceipt.controlRevision&&c.nativeReceipt.controlRevision==c.control;
 e.restorationAdmissionBound=c.restoration&&c.control&&SGAutoDJControlEpochRead()==c.control&&
  (offCleanupShape||typedControlShape||sourceEndShape);
 e.controlChangeAuthorized=e.restorationAdmissionBound;
 e.sourceIdentityChanged=sg_current_refresh_receipt::nativeOccurrenceChanged(r.identity,refreshCandidateIdentity(c));
 e.currentSourceBound=refreshEndedCurrentSourceBound(session,c);
 e.controllerURIMatches=rr.text(controller+0x480,c.uri,1024,&uriCacheKnown)&&uriCacheKnown;
 // The Main player metadata is a projection. It is retained for provenance and
 // a precise key diff, but cannot stand in for the complete actual native map.
 // This copy is made only inside the existing held-owner Core reader callback;
 // it owns bytes, never a source pointer or authority for a later callback.
 RefreshMap nativeMap;const double copyAt=NSProcessInfo.processInfo.systemUptime;
 e.nativeMapCopied=e.currentSourceBound&&e.controllerURIMatches&&refreshCopyNativeMap(source,nativeMap);
 e.nativeMapTransactionAbsent=e.nativeMapCopied&&!nativeMap.count("vitrine.autodj.transaction");
 std::string primary,secondary,primaryAgain,secondaryAgain;
 e.protectedCachesReadable=refreshReadText(rr,controller+0x678,4096,primary)&&
  refreshReadText(rr,controller+0x690,4096,secondary);
 e.ownedRecipeAbsent=e.protectedCachesReadable&&primary!=r.recipe&&secondary!=r.recipe;
 // Recheck the complete map, both complete cache strings, and current identity.
 // A concurrent mutation defers this same receipt; no same-pass recapture can
 // turn a changed map or cache into permission to retire it.
 e.currentMapMatches=e.nativeMapCopied&&refreshMapMatches(source,nativeMap);
 e.protectedCachesRechecked=e.protectedCachesReadable&&
  refreshReadText(rr,controller+0x678,4096,primaryAgain)&&refreshReadText(rr,controller+0x690,4096,secondaryAgain)&&
  primaryAgain==primary&&secondaryAgain==secondary;
 e.sourceIdentityRechecked=e.currentSourceBound&&refreshEndedCurrentSourceBound(session,c);
 e.controllerURIMatches=e.controllerURIMatches&&rr.text(controller+0x480,c.uri,1024,&uriCacheKnown)&&uriCacheKnown;
 const double recheckedAt=NSProcessInfo.processInfo.systemUptime;
 e.admissionOpen=sg_current_refresh_job::windowOpen(recheckedAt,c.capturedAt,c.admissionExpiresAt);
 e.controlMatches=SGAutoDJControlEpochRead()==c.control;
 const bool ended=sg_current_refresh_receipt::maySettleEnded(r.identity,c.nativeReceipt,e);
 // This receipt cannot prove that an already admitted overlap was retracted.
 if(ended&&currentRefreshReceipt.get()==&r){refreshRetireReceipt();refreshEndedReceipts.fetch_add(1);}
 NSMutableDictionary*d=[refreshCleanupAnswer(c,ended?@"source-ended-current-cache-no-longer-owned":@"owned-source-ended-or-replaced-deferred",
  ended?@"endedAndNoLongerOwned":@"deferred",receiptMatched)mutableCopy];
 d[@"sourceEnded"]=@(e.sourceIdentityChanged);d[@"newCacheRecipeReadable"]=@(e.protectedCachesReadable);
 d[@"newCacheOursAbsenceObservationOnly"]=@(e.ownedRecipeAbsent);d[@"newActualCurrentMapMatches"]=@(e.currentMapMatches);
 d[@"newCacheProtectedRecipeAbsentVerified"]=@(ended);d[@"oldSourceRestored"]=@NO;d[@"alreadyAdmittedOverlapRetracted"]=@NO;
 NSMutableDictionary*comparison=[NSMutableDictionary dictionary];
 comparison[@"expectedMetadataOrigin"]=@"submitted-current-candidate.metadata";
 comparison[@"nativeMetadataOrigin"]=@"held-core.session.actual-current-source.metadata";
 comparison[@"nativeMetadataReader"]=@"refreshCopyNativeMap";
 comparison[@"submittedMetadataSource"]=@"main-current-snapshot.metadata";
 comparison[@"expectedMetadataCount"]=@(c.metadata.size());comparison[@"nativeMetadataCopyReadable"]=@(e.nativeMapCopied);
 comparison[@"submittedCapturedAt"]=@(c.capturedAt);comparison[@"nativeCopiedAt"]=@(copyAt);
 comparison[@"nativeRecheckedAt"]=@(recheckedAt);
 comparison[@"nativeCopyRechecked"]=@(e.currentMapMatches);
 // Different origins and different values are observations, not proof that
 // either snapshot is stale. Only the native copy supplies terminal equality.
 comparison[@"terminalComparisonOperand"]=@"held-core-owned-actual-current-map-copy";
 if(e.nativeMapCopied)refreshOwnedMapDiagnostics(comparison,c.metadata,nativeMap,
  @"submitted-current-candidate.metadata",@"held-core.session.actual-current-source.metadata");
 d[@"currentMetadataComparison"]=comparison;
 if(e.nativeMapCopied&&!e.currentMapMatches){NSMutableDictionary*changed=[NSMutableDictionary dictionary];
  refreshMapDiagnostics(changed,source,nativeMap,@"held-core-owned-actual-current-map-copy",
   @"held-core.session.actual-current-source.metadata-after-recheck-failed");d[@"nativeMapRecheckMismatch"]=changed;}
 d[@"cleanupEvidence"]=@{@"admissionOpen":@(e.admissionOpen),@"restorationAdmissionBound":@(e.restorationAdmissionBound),
  @"offAdmissionBound":@(!c.enabled&&e.restorationAdmissionBound),@"controlChangeAdmissionBound":@(c.enabled&&c.controlChangeCleanup&&e.restorationAdmissionBound),
  @"sourceEndProofAdmissionBound":@(c.enabled&&c.sourceEndProofOnly&&e.restorationAdmissionBound),
  @"sourceIdentityChanged":@(e.sourceIdentityChanged),
  @"currentSourceBound":@(e.currentSourceBound),@"currentMapMatches":@(e.currentMapMatches),
  @"nativeMapCopied":@(e.nativeMapCopied),@"nativeMapTransactionAbsent":@(e.nativeMapTransactionAbsent),
  @"sourceIdentityRechecked":@(e.sourceIdentityRechecked),@"protectedCachesRechecked":@(e.protectedCachesRechecked),
  @"controllerURIMatches":@(e.controllerURIMatches),@"protectedCachesReadable":@(e.protectedCachesReadable),
  @"ownedRecipeAbsent":@(e.ownedRecipeAbsent),@"controlMatches":@(e.controlMatches)};
 return [d copy];
}
NSDictionary *refreshSettledRestoration(const CurrentRefreshCandidate&c,const CurrentRefreshReceipt&r,
                                        const sg_current_refresh_draft::OwnerProof&p,
                                        const sg_current_refresh_draft::Expected&expected){
 using namespace sg_current_refresh_draft;
 const auto current=Capture(p,expected,Action::Observe,refreshVM,SGAutoDJControlEpochRead);
 const bool map=current.observationOwnerQualified&&refreshMapMatches(current.actualSource,c.metadata);
 const std::string live=expected.liveRecipe.present?std::string(expected.liveRecipe.bytes,expected.liveRecipe.count):std::string();
 RefreshReader rr;const bool cache=map&&rr.text(p.controller+0x678,r.restoredRecipe,4096)&&rr.text(p.controller+0x690,std::string(),4096);
 const bool restored=r.restorationCompleted&&r.restoredRecipePresent==expected.liveRecipe.present&&r.restoredRecipe==live&&
  live!=r.recipe&&cache&&SGAutoDJControlEpochRead()==c.control&&
  sg_current_refresh_job::windowOpen(NSProcessInfo.processInfo.systemUptime,c.capturedAt,c.admissionExpiresAt);
 NSMutableDictionary*d=[refreshCleanupAnswer(c,restored?@"protected-native-cache-restoration-revalidated":@"settled-native-cache-revalidation-deferred",
  restored?@"restored":@"deferred",true,NO,restored,restored)mutableCopy];
 d[@"restorationPreviouslyCompleted"]=@(restored);d[@"freshCurrentMapMatches"]=@(map);d[@"freshProtectedCacheMatches"]=@(cache);
 return [d copy];
}
static NSString *refreshCacheState(sg_current_refresh_draft::CachedRecipeState state) {
 using sg_current_refresh_draft::CachedRecipeState;
 switch(state){
  case CachedRecipeState::Unread:return @"unchecked";
  case CachedRecipeState::Unreadable:return @"unreadable";
  case CachedRecipeState::Empty:return @"empty";
  case CachedRecipeState::Selected:return @"selected-recipe";
  case CachedRecipeState::Baseline:return @"lease-baseline";
  case CachedRecipeState::Other:return @"different-recipe";
 }
 return @"unchecked";
}
NSDictionary *currentRefreshOnCore(uintptr_t session,uintptr_t table,uintptr_t controller,const Image&image,const ProbeInput&input){
 const auto job=input.currentRefreshJob;const auto c=job?job->candidate:nullptr;
 bool receiptMatched=false;
 const auto fail=[&](NSString*reason)->NSDictionary*{
  return c&&c->restoration?refreshCleanupAnswer(*c,reason,@"deferred",receiptMatched):refreshAnswer(reason);};
 if(!job||!c||!job->state.queued()){refreshNextWitness.reset();return fail(@"job-cancelled-before-core-proof");}
 if(c->restoration||SGAutoDJControlEpochRead()!=c->control||currentRefreshReceipt)refreshNextWitness.reset();
 uintptr_t original=0;if(!refreshLayout(image,session,table,controller,original)){refreshNextWitness.reset();return fail(@"current-refresh-original-or-layout-mismatch");}
 if(!c->restoration&&currentRefreshReceipt&&currentRefreshReceipt->unknown)return fail(@"prior-refresh-receipt-unknown-no-retry");
 if(!c->restoration&&!job->probe&&currentRefreshReceipt)return fail(@"prior-refresh-receipt-unsettled");
 const CurrentRefreshReceipt*cleanupReceipt=nullptr;bool revalidateSettled=false;
 if(c->restoration){
  cleanupReceipt=currentRefreshReceipt?currentRefreshReceipt.get():settledRefreshReceipt.get();
  if(!cleanupReceipt)return fail(@"no-owned-refresh-receipt");
  receiptMatched=sg_current_refresh_receipt::matches(cleanupReceipt->identity,c->nativeReceipt);
  if(!receiptMatched)return fail(@"native-refresh-receipt-identity-mismatch");
  const auto&r=*cleanupReceipt;
  if(r.unknown||!r.applied)return refreshCleanupAnswer(*c,@"prior-refresh-receipt-unknown-no-retry",@"unknown",true);
  if(sg_current_refresh_receipt::nativeOccurrenceChanged(r.identity,refreshCandidateIdentity(*c)))
   return refreshEndedCleanup(*c,r,session,controller);
  if(c->sourceEndProofOnly)return fail(@"source-end-proof-requires-changed-native-occurrence");
  // A playbackID-only change or pointer replacement does not prove the original
  // source ended and cannot authorize restoration against another controller.
  if(r.identity.playbackID!=c->playback||r.sessionEqualityOnly!=session||r.controllerEqualityOnly!=controller)
   return fail(@"owned-source-or-controller-identity-changed-deferred");
  revalidateSettled=!currentRefreshReceipt;
 }
 using namespace sg_current_refresh_draft;
 OwnerProof p;p.session=session;p.controller=controller;p.nativeImageVerified=image.verified;p.originalC0Verified=true;p.onCore=true;p.ownerHeld=true;
 p.sid=c->sid.data();p.sidBytes=c->sid.size();p.contextURI=c->context.data();p.contextBytes=c->context.size();
 p.currentURI=c->uri.data();p.currentURIBytes=c->uri.size();p.currentUID=c->uid.data();p.currentUIDBytes=c->uid.size();p.controlRevision=c->control;
 Expected expected;expected.liveRecipe=refreshField(c->metadata,"automix.auto_transition_recipe");expected.liveMode=refreshField(c->metadata,"automix.mode");expected.liveSpeed=refreshField(c->metadata,"item.speed");
 if(!c->baselineRecipe.empty())expected.baselineRecipe={true,c->baselineRecipe.data(),c->baselineRecipe.size()};
 if(c->restoration){const auto&r=*cleanupReceipt;expected.priorOwnedAttemptRecorded=r.attempted;expected.conditionalMetadataCleanupComplete=true;
  expected.priorOwnedRecipe=r.recipe.data();expected.priorOwnedRecipeBytes=r.recipe.size();
  if(expected.liveRecipe.present&&expected.liveRecipe.count==r.recipe.size()&&!std::memcmp(expected.liveRecipe.bytes,r.recipe.data(),r.recipe.size()))return fail(@"live-current-still-has-owned-recipe");
  if(revalidateSettled)return refreshSettledRestoration(*c,r,p,expected);
 }
 const Action action=c->restoration?Action::Cleanup:
#if SG_DRIVER
     (c->consumedModeExperiment?Action::ConsumedDiagnostic:Action::Publish);
 expected.consumedModeProof=c->consumedModeExperiment;
#else
     Action::Publish;
#endif
 const auto pre=Capture(p,expected,action,refreshVM,SGAutoDJControlEpochRead);
 RefreshMap actualMapOperand;
 bool canvasProjectionAccepted=false;
 const bool fullMap=pre.proposedCallGuardPassed&&refreshCurrentMapOperand(pre.actualSource,c->metadata,c->restoration,
  actualMapOperand,!c->restoration,&canvasProjectionAccepted);
 if(!fullMap||SGAutoDJControlEpochRead()!=c->control){
  refreshNextWitness.reset();
  NSMutableDictionary*d=[fail(pre.cleanupDeferredPastTrack?@"cleanup-deferred-past-track":@"current-refresh-guard-or-full-map-rejected")mutableCopy];
  refreshFlagDiagnostics(d,controller);if(pre.currentMatches)refreshMapDiagnostics(d,session+0x4D8,c->metadata);
  d[@"trustedCurrentModePresent"]=@(expected.liveMode.present);
  d[@"trustedCurrentModeAuto"]=@(expected.liveMode.present&&expected.liveMode.count==4&&!std::memcmp(expected.liveMode.bytes,"auto",4));
  d[@"guardOwnerQualified"]=@(pre.ownerQualified);d[@"guardActualCurrentMatches"]=@(pre.currentMatches);
  d[@"guardCachedURIMatches"]=@(pre.cachedURIMatches);d[@"guardFlagsCompatible"]=@(pre.flagsCompatible);
  d[@"guardActualFieldsMatch"]=@(pre.liveFieldsMatch);d[@"guardCachedRecipesMatch"]=@(pre.cachedRecipesMatch);
  d[@"guardDefaultSpeedCompatible"]=@(pre.defaultSpeedCompatible);d[@"guardControlMatches"]=@(pre.controlMatches);
  d[@"guardDefaultSpeedChecked"]=@(pre.defaultSpeedChecked);
  d[@"guardPrimaryCachedRecipe"]=refreshCacheState(pre.primaryRecipe);
  d[@"guardAlternateCachedRecipe"]=refreshCacheState(pre.alternateRecipe);
  d[@"fullActualCurrentMapMatches"]=@(fullMap);d[@"guardPassed"]=@(pre.proposedCallGuardPassed);d[@"cleanupDeferredPastTrack"]=@(pre.cleanupDeferredPastTrack);return d;}
 if(!c->restoration){uintptr_t nextSource=0;const bool projectedMapMatches=refreshProposedNextMatches(session,*c,&nextSource);
  if(!nextSource){refreshNextWitness.reset();return fail(@"proposed-next-identity-or-policy-mismatch");}
  if(!projectedMapMatches){
   const int witness=refreshNextWitnessCheck(session,controller,nextSource,*c,NSProcessInfo.processInfo.systemUptime);
   if(!job->state.queued()||SGAutoDJControlEpochRead()!=c->control){refreshNextWitness.reset();return fail(@"native-next-witness-cancelled-before-admission");}
   if(witness!=1){NSMutableDictionary*d=[fail(witness==0?@"native-next-witness-captured-retry-required":@"native-next-witness-rejected-before-admission")mutableCopy];
    d[@"proposedNextIdentityAndPolicyMatch"]=@YES;NSMutableDictionary*map=[NSMutableDictionary dictionary];
    refreshMapDiagnostics(map,nextSource,c->nextMetadata,@"submitted-next-candidate.nextMetadata",
     @"held-core.session.first-forward-source.metadata");d[@"nextMetadataMismatch"]=map;return d;}
  }else refreshNextWitness.reset();
 }
 if(!sg_current_refresh_job::windowOpen(NSProcessInfo.processInfo.systemUptime,c->capturedAt,c->admissionExpiresAt)){refreshNextWitness.reset();return fail(@"candidate-admission-window-expired");}
 if(job->probe){refreshNextWitness.reset();NSMutableDictionary*d=[fail(@"probe-eligible-no-call")mutableCopy];d[@"guardPassed"]=@YES;d[@"fullActualCurrentMapMatches"]=@YES;d[@"proposedNextRecordMatches"]=@YES;d[@"observedNativeSelectedUIDBound"]=@NO;return d;}
 // These are cached mode observations tied to this occurrence/control, not an
 // observation that the renderer selected or executed this recipe.
 NSDictionary*beforeModes=refreshControllerModes(image,controller,*c,pre.currentMatches&&pre.cachedURIMatches&&fullMap);
 // Prepare an immutable attempted receipt BEFORE mutation, commit after admission.
 std::unique_ptr<CurrentRefreshReceipt> attempted;
 if(!c->restoration){attempted.reset(new CurrentRefreshReceipt);
  attempted->identity=refreshCandidateIdentity(*c,NSUUID.UUID.UUIDString.UTF8String);
  if(!sg_current_refresh_receipt::valid(attempted->identity))return fail(@"native-refresh-receipt-identity-invalid");
  attempted->recipe=c->recipe;attempted->sessionEqualityOnly=session;attempted->controllerEqualityOnly=controller;attempted->attempted=true;
 }
 if(refreshNextWitness&&NSProcessInfo.processInfo.systemUptime>=refreshNextWitness->expiresAt){refreshNextWitness.reset();return fail(@"native-next-witness-expired-before-admission");}
 // Revalidate the complete owner/occurrence/control proof after capturing the
 // map operand and immediately before admission. A changed identity or map is
 // a read-only deferral; this receipt remains available for a fresh attempt.
 if(c->restoration){const auto current=Capture(p,expected,action,refreshVM,SGAutoDJControlEpochRead);
  if(!current.proposedCallGuardPassed||current.actualSource!=pre.actualSource||
     !refreshMapMatches(current.actualSource,actualMapOperand)||SGAutoDJControlEpochRead()!=c->control)
   return fail(@"current-cleanup-owner-or-map-changed-before-admission");}
 if(SGAutoDJControlEpochRead()!=c->control||!sg_current_refresh_job::windowOpen(NSProcessInfo.processInfo.systemUptime,c->capturedAt,c->admissionExpiresAt)||!job->state.admit()){refreshNextWitness.reset();return fail(@"job-cancelled-before-native-call");}
 refreshNextWitness.reset();
 if(attempted){settledRefreshReceipt.reset();currentRefreshReceipt=std::move(attempted);}
 currentRefreshReceipt->unknown=true;refreshReceiptPublishFlags();refreshAttempts.fetch_add(1);
 bool returned=false;uint64_t result=UINT64_MAX;
 try{result=reinterpret_cast<OriginalC0>(original)(reinterpret_cast<void*>(controller),nullptr,nullptr,reinterpret_cast<const void*>(pre.actualSource));returned=true;}
 catch(...){refreshUnknownOutcomes.fetch_add(1);
  NSDictionary*d=c->restoration?refreshCleanupAnswer(*c,@"native-refresh-exception-partial-unknown",@"unknown",true,YES):refreshAnswer(@"native-refresh-exception-partial-unknown",YES);
  return refreshWithModes(d,*c,beforeModes,refreshControllerModes(image,controller,*c,false),canvasProjectionAccepted);}
 // Re-run owner/current/map policy under the same fresh held Core lifetime. Cache
 // matching intentionally changes after the call, so this is not another admission.
 const auto post=Capture(p,expected,action,refreshVM,SGAutoDJControlEpochRead);
 const bool stable=post.ownerQualified&&post.currentMatches&&post.cachedURIMatches&&post.flagsCompatible&&post.removedEmpty&&post.backendFalse&&post.nonceAbsent&&post.liveFieldsMatch&&post.controlMatches&&
  refreshMapMatches(pre.actualSource,actualMapOperand)&&SGAutoDJControlEpochRead()==c->control;
 RefreshReader rr;const std::string baseline=expected.liveRecipe.present?std::string(expected.liveRecipe.bytes,expected.liveRecipe.count):std::string();
 const bool protectedCache=rr.text(controller+0x678,baseline,4096)&&rr.text(controller+0x690,std::string(),4096);
 const sg_default_speed::Preconditions speedProof{true,true,true,true};const auto speed=stable?sg_default_speed::Capture(speedProof,pre.actualSource,controller,refreshVM):sg_default_speed::Result{};
 NSDictionary*afterModes=refreshControllerModes(image,controller,*c,stable);
 const bool completed=returned&&result==0&&stable&&protectedCache&&speed.compatibleAbsent&&SGAutoDJControlEpochRead()==c->control;
 if(!completed){refreshUnknownOutcomes.fetch_add(1);refreshReceiptPublishFlags();
  NSDictionary*base=c->restoration?refreshCleanupAnswer(*c,@"native-refresh-postconditions-unknown",@"unknown",true,YES):refreshAnswer(@"native-refresh-postconditions-unknown",YES);
  NSMutableDictionary*d=[base mutableCopy];d[@"originalReturnedNormally"]=@(returned);d[@"originalReturnZero"]=@(returned&&result==0);
  d[@"postOwnerQualified"]=@(post.ownerQualified);d[@"postActualCurrentMatches"]=@(post.currentMatches);
  d[@"postCachedURIMatches"]=@(post.cachedURIMatches);d[@"postNativeFlagsCompatible"]=@(post.flagsCompatible);
  d[@"postActualFieldsMatch"]=@(post.liveFieldsMatch);d[@"postControlMatches"]=@(post.controlMatches);
  d[@"postSourcePolicyAndFullMapStable"]=@(stable);d[@"postProtectedCacheMatches"]=@(protectedCache);d[@"postDefaultSpeedCompatible"]=@(speed.compatibleAbsent);
  return refreshWithModes(d,*c,beforeModes,afterModes,canvasProjectionAccepted);}
 // Normal return0 + stable source/protected cache prove this call's receipt. The
 // private profile bytes and the renderer selection are not independently proved.
 refreshCompletions.fetch_add(1);currentRefreshReceipt->unknown=false;currentRefreshReceipt->applied=true;
 if(c->restoration){currentRefreshReceipt->restorationCompleted=true;
  currentRefreshReceipt->restoredRecipePresent=expected.liveRecipe.present;currentRefreshReceipt->restoredRecipe=baseline;
  refreshRetireReceipt();refreshRestorations.fetch_add(1);
  return refreshWithModes(refreshCleanupAnswer(*c,@"protected-native-cache-restored",@"restored",true,YES,YES,YES),*c,beforeModes,afterModes);}
 refreshReceiptPublishFlags();
 return refreshWithModes(refreshAnswer(@"native-current-recipe-cache-refreshed-await-natural-calculation",YES,YES),*c,beforeModes,afterModes,canvasProjectionAccepted);
}
