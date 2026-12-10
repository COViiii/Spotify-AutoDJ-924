// Included inside the existing anonymous namespace before ProbeInput.
using RefreshMap=std::map<std::string,std::string>;
struct CurrentRefreshCandidate {
 std::string sid,context,playback,uri,uid,nextURI,nextUID,recipe,baselineRecipe;RefreshMap metadata,nextMetadata;
 uint64_t control=0,canonicalIncomingQueueGeneration=0;double canonicalIncomingQueueReceivedAt=0,capturedAt=0,admissionExpiresAt=0;bool restoration=false,enabled=false,controlChangeCleanup=false,sourceEndProofOnly=false,consumedModeExperiment=false,catalogueIncomingAlreadyAuto=false,manualIncomingAlreadyAuto=false,manualReturnIncomingAlreadyAuto=false;
 bool catalogueRecommendationIncomingAlreadyAuto=false;
 std::string recommendationSeedTrack;
 sg_current_refresh_receipt::Identity nativeReceipt;
};
// Authorization shape only; the typed control-change marker is minted by the
// private runtime route. Public diagnostic candidates remain OFF-only.
inline bool currentRefreshAdmissionShape(bool restoration,bool enabled,bool controlChangeCleanup,bool sourceEndProofOnly,
                                        uint64_t receiptControl,uint64_t control) noexcept {
 if(!control)return false;
 if(!restoration)return enabled&&!controlChangeCleanup&&!sourceEndProofOnly;
 if(controlChangeCleanup&&sourceEndProofOnly)return false;
 if(controlChangeCleanup)return enabled&&receiptControl&&receiptControl!=control;
 if(sourceEndProofOnly)return enabled&&receiptControl&&receiptControl==control;
 return !enabled;
}
struct CurrentRefreshJob {
 sg_current_refresh_job::State state;std::shared_ptr<const CurrentRefreshCandidate> candidate;
 bool probe=false;NSDictionary *result=nil;
};
struct CurrentRefreshReceipt {
 sg_current_refresh_receipt::Identity identity;std::string recipe;uintptr_t sessionEqualityOnly=0,controllerEqualityOnly=0;
 bool attempted=false,unknown=true,applied=false;
 bool restorationCompleted=false,restoredRecipePresent=false;std::string restoredRecipe;
};
std::unique_ptr<CurrentRefreshReceipt> currentRefreshReceipt; // Core-only payload
// One bounded terminal record lets a fresh held-Core read revalidate a terminal
// result if playback/control moved before its Main callback. Never read through
// its saved equality tokens. A new admitted publication replaces this record.
std::unique_ptr<CurrentRefreshReceipt> settledRefreshReceipt;
std::atomic<bool> refreshCommandPending{false},refreshReceiptActive{false},refreshReceiptUnknown{false},refreshReceiptApplied{false};
std::atomic<uint64_t> refreshAttempts{0},refreshCompletions{0},refreshRestorations{0},refreshUnknownOutcomes{0},refreshJobTimeouts{0},refreshEndedReceipts{0};
