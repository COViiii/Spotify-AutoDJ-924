#import "SGMixAudioWitness.h"
#import <Accelerate/Accelerate.h>
#include <atomic>
#include <algorithm>
#include <cmath>
#include <mach/mach_time.h>

namespace {
// The observed Spotify source PCM is 44.1 kHz. The output AudioUnit may
// render at 48 kHz, so compare both streams on this common analysis grid.
constexpr double sampleRate = 44100.0 / 8.0;
constexpr size_t capacity = 12288;
constexpr size_t analysisFrames = 1536;
constexpr size_t phaseGuard = 2;
constexpr double maximumLead = 1.65;
struct AudioStream {
    uintptr_t key = 0;
    uint64_t ticks = 0, identity = 0;
    size_t write = 0, count = 0;
    float carry = 0;
    float lowpass[3] = {};
    double carryCount = 0;
    float pcm[capacity];
};
AudioStream sources[3], output;
std::atomic_flag lock = ATOMIC_FLAG_INIT;
std::atomic<bool> armed{false};
std::atomic<unsigned> gaps{0};
std::atomic<uint64_t> latestOutputEpoch{0};
double secondsPerTick;
uint64_t outputEpoch, nextSourceIdentity;
double outputRate;
dispatch_source_t timer;
uint64_t confirmedTicks, confirmedEpoch, soloIncomingTicks;
uint64_t dominanceTicks;
int dominance;
#if SG_DRIVER
NSDictionary *snapshot;
NSMutableArray<NSDictionary *> *history;
#endif
uint64_t generation;

double seconds(uint64_t ticks) { return ticks * secondsPerTick; }

void resetStream(AudioStream &stream) {
    stream.count = stream.write = stream.carryCount = 0;
    stream.carry = 0;
    for (float &stage : stream.lowpass) stage=0;
    stream.ticks = 0;
}

void append(AudioStream &stream, const float *a, const float *b, size_t stride, size_t frames, uint64_t ticks,
    double framesPerPoint = 8.0) {
    double interval = stream.ticks ? seconds(ticks) - seconds(stream.ticks) : 0;
    if (interval < 0 || interval > .14) resetStream(stream);
    // Apply the same physical antialias passband before either sample rate is
    // reduced. Box averages alone alias different parts of the spectrum when
    // a decoder starts between output bins, even on the identical recording.
    const float alpha=1.f-(float)std::exp(-2.*M_PI*1500./(sampleRate*framesPerPoint));
    for (size_t i = 0; i < frames; ++i) {
        float value = (a[i*stride] + b[i*stride]) * .5f;
        value = std::isfinite(value) ? std::max(-4.f, std::min(value, 4.f)) : 0;
        for (float &stage : stream.lowpass) {
            stage+=alpha*(value-stage);
            value=stage;
        }
        const double share = std::min(1., framesPerPoint - stream.carryCount);
        stream.carry += value * share;
        stream.carryCount += share;
        if (stream.carryCount < framesPerPoint) continue;
        stream.pcm[stream.write] = stream.carry / framesPerPoint;
        stream.write = (stream.write + 1) % capacity;
        stream.count = std::min(capacity,stream.count+1);
        stream.carryCount = 1. - share;
        stream.carry = value * stream.carryCount;
    }
    stream.ticks = ticks;
}

struct LinearPCM {
    size_t count;
    uint64_t ticks, identity;
    float pcm[capacity];
};

void copyStream(const AudioStream &stream, LinearPCM &linear) {
    linear.count = stream.count;
    linear.ticks = stream.ticks;
    linear.identity = stream.identity;
    const auto start = (stream.write + capacity-stream.count)%capacity;
    const auto first = std::min(stream.count,capacity-start);
    std::copy_n(stream.pcm+start,first,linear.pcm);
    std::copy_n(stream.pcm,stream.count-first,linear.pcm+first);
}

// 100–2450 Hz Butterworth bandpass at the decimated rate. Use the same
// passband for the two sources and output, away from DC and Nyquist.
void filterPCM(float *data,size_t count) {
    constexpr float coefficients[][5] = {
        {.719952637f,1.43990527f,.719952637f,1.51178955f,.610827385f},
        {1.f,-2.f,1.f,-1.83894182f,.851194491f}
    };
    for (const auto &k:coefficients) {
        float s1=0,s2=0;
        for (size_t i=0;i<count;++i) {
            const float x=data[i], y=k[0]*x+s1;
            s1=k[1]*x-k[3]*y+s2;
            s2=k[2]*x-k[4]*y;
            data[i]=y;
        }
    }
}

struct Candidate {
    float corr=0, margin=0, gain=0, explained=0, fraction=0;
    double leadSeconds=0;
    size_t start=0;
};

float interpolated(const float *samples, size_t position, float fraction) {
    if (fraction>0.f) return samples[position]+fraction*(samples[position+1]-samples[position]);
    if (fraction<0.f) return samples[position]-fraction*(samples[position-1]-samples[position]);
    return samples[position];
}
Candidate match(const LinearPCM &deck, const float *fragment, float energy, uint64_t outputTicks) {
    if (energy <= 1.e-7f || deck.count < analysisFrames || !deck.ticks) return {};
    // A source can precede its corresponding output by queued native render
    // time. Limit the search to this physical clock neighborhood, rather than
    // matching arbitrary earlier repetitions in the song.
    const double drift = seconds(deck.ticks) - seconds(outputTicks);
    const long end = static_cast<long>(deck.count-analysisFrames)-lround((drift-.08)*sampleRate);
    const long start = static_cast<long>(deck.count-analysisFrames)-lround((drift+maximumLead)*sampleRate);
    const size_t lo = static_cast<size_t>(std::max(0L,start));
    const long hi = std::min(static_cast<long>(deck.count-analysisFrames),end);
    if (hi<0 || lo>static_cast<size_t>(hi)) return {};
    const size_t count = static_cast<size_t>(hi)-lo+1;
    float dot[capacity], score[capacity];
    vDSP_conv(deck.pcm+lo,1,fragment,1,dot,1,count,analysisFrames);
    float e = 0;
    vDSP_svesq(deck.pcm+lo,1,&e,analysisFrames);
    Candidate found;
    for (size_t i=0;i<count;++i) {
        score[i] = e>1.e-7f ? dot[i]/std::sqrt(e*energy) : 0;
        if (score[i]>found.corr) {
            found.corr=score[i]; found.start=lo+i; found.gain=dot[i]/e;
        }
        if (i+1<count) {
            const float first=deck.pcm[lo+i], last=deck.pcm[lo+i+analysisFrames];
            e += last*last-first*first;
        }
    }
    float other=0;
    for (size_t i=0;i<count;++i) {
        const size_t where=lo+i;
        if (where+140<found.start || where>found.start+140) other=std::max(other,score[i]);
    }
    // Decimation phases need not agree across the native decks and output.
    // Refine the winning lag between adjacent samples, then remeasure the
    // normalized score and gain. Keep the integer match if refinement is worse.
    const size_t index=found.start>=lo ? found.start-lo : 0;
    if (index>0 && index+1<count) {
        const float curvature=score[index-1]-2*score[index]+score[index+1];
        if (curvature<-1.e-6f) {
            const float fraction=std::max(-.5f,std::min(.5f,.5f*(score[index-1]-score[index+1])/curvature));
            float signalEnergy=0, cross=0;
            for (size_t i=0;i<analysisFrames;++i) {
                const float value=interpolated(deck.pcm,found.start+i,fraction);
                signalEnergy+=value*value;
                cross+=value*fragment[i];
            }
            const float refined=signalEnergy>1.e-7f ? cross/std::sqrt(signalEnergy*energy) : 0;
            if (refined>found.corr) {
                found.corr=refined;
                found.gain=cross/signalEnergy;
                found.fraction=fraction;
            }
        }
    }
    found.margin=found.corr-other;
    found.explained=found.corr*found.corr;
    found.leadSeconds=(static_cast<double>(deck.count-analysisFrames)-found.start-found.fraction)/sampleRate-drift;
    return found;
}

NSDictionary *evaluate(uint64_t token) {
    LinearPCM decks[3]={}, mixed={};
    unsigned count=0;
    uint64_t epoch=0;
    const auto now=mach_absolute_time();
    if (lock.test_and_set(std::memory_order_acquire)) return @{@"reason":@"snapshot-busy"};
    if (armed.load(std::memory_order_relaxed) && token==generation) {
        for (const auto &deck:sources) {
            // A decoder can stop producing before its buffered tail reaches
            // speaker output. Keep that tail within the matching lag budget.
            if (!deck.key || deck.count<analysisFrames ||
                seconds(now)-seconds(deck.ticks)>maximumLead+.21) continue;
            copyStream(deck,decks[count]);
            ++count;
        }
        if (count && output.count>=analysisFrames+phaseGuard && seconds(now)-seconds(output.ticks)<=.21) {
            copyStream(output,mixed);
            epoch=outputEpoch;
        }
    }
    lock.clear(std::memory_order_release);
    if (!mixed.count) return @{@"reason":@"needs-two-current-sources", @"sourceCount":@(count)};
    filterPCM(mixed.pcm,mixed.count);
    for (unsigned i=0;i<count;++i) filterPCM(decks[i].pcm,decks[i].count);
    // Leave a sample on either side of a zero-lag match, so the fractional
    // refinement also works for the newest aligned deck and output spans.
    const float *samples=mixed.pcm+mixed.count-analysisFrames-phaseGuard;
    const uint64_t analysisTicks=mixed.ticks-(uint64_t)llround(phaseGuard/sampleRate/secondsPerTick);
    float energy=0;
    vDSP_svesq(samples,1,&energy,analysisFrames);
    Candidate candidates[3];
    unsigned primary=0;
    for (unsigned i=0;i<count;++i) {
        candidates[i]=match(decks[i],samples,energy,analysisTicks);
        if (candidates[i].corr>candidates[primary].corr) primary=i;
    }
    if (count==1) {
        const Candidate &only=candidates[0];
        return @{@"audioEpoch":@(epoch), @"audioHostTicks":@(mixed.ticks),
            @"soloSource":@(only.corr>.96f && only.margin>.20f ? decks[0].identity : 0)};
    }
    const auto lead=candidates[primary];
    float remainder[analysisFrames], remainingEnergy=0;
    const float *first=decks[primary].pcm;
    for (size_t i=0;i<analysisFrames;++i)
        remainder[i]=samples[i]-lead.gain*interpolated(first,lead.start+i,lead.fraction);
    vDSP_svesq(remainder,1,&remainingEnergy,analysisFrames);
    unsigned secondary=primary==0 ? 1 : 0;
    Candidate second=match(decks[secondary],remainder,remainingEnergy,analysisTicks);
    if (count==3) {
        // A prefetched third decoder can coexist with A/B. Accept it as a
        // deck only if it explains the residual more distinctly than its peer.
        unsigned other=3-primary-secondary;
        Candidate alternative=match(decks[other],remainder,remainingEnergy,analysisTicks);
        if (fabs(alternative.corr-second.corr)<.08f && std::max(alternative.corr,second.corr)>.36f)
            return @{@"reason":@"ambiguous-rendered-sources"};
        if (alternative.corr>second.corr) { secondary=other; second=alternative; }
        if (fabs(lead.corr-candidates[3-primary-secondary].corr)<.08f)
            return @{@"reason":@"ambiguous-rendered-sources"};
    }
    const float secondContribution=second.explained*remainingEnergy/std::max(1.e-9f,energy);
    const bool overlap=lead.corr>=.57f && lead.margin>=.18f && second.corr>=.49f && second.margin>=.13f &&
        secondContribution>=.055f && lead.explained+secondContribution>=.57f;
    // A looped rhythm can produce several similar peaks. In that case require
    // both components to agree on the physical lead and corroborate that
    // mapping in another window before asserting two-source output.
    const bool leadAgreement=lead.corr>=.56f && lead.margin>=.20f && second.corr>=.60f &&
        second.margin>=.035f && secondContribution>=.12f && lead.explained+secondContribution>=.55f &&
        std::fabs(lead.leadSeconds-second.leadSeconds)<=.025;
    // Heavily filtered or faded decks can be quiet. Admit the quieter fit
    // only when both matches are distinctive; the caller still requires
    // three independently sampled windows with consistent lags.
    const bool quietDistinctFit=lead.corr>=.72f && lead.margin>=.20f &&
        second.corr>=.65f && second.margin>=.18f && secondContribution>=.035f;
    // At the start of a steep fade the incoming deck can account for only
    // about one percent of the output energy. Both peaks must be distinct
    // and resolve to the same output delay to admit that quieter fit.
    const bool quietAlignedFit = lead.corr >= .90f && lead.margin >= .25f &&
        second.corr >= .36f && second.margin >= .12f && secondContribution >= .008f &&
        std::fabs(lead.leadSeconds - second.leadSeconds) <= .004;
    // At a vocal or instrumental pickup the second deck can be 20–30 dB
    // below the first. Demand distinctive residual correlation on a common
    // output clock; the caller corroborates it in three consecutive windows.
    const bool quietPickup=lead.corr>=.95f && lead.margin>=.22f &&
        second.corr>=.60f && second.margin>=.20f && secondContribution>=.001f &&
        secondContribution*energy/analysisFrames>1.e-7f &&
        std::fabs(lead.leadSeconds-second.leadSeconds)<=.002;
    // A swept primary can dominate the residual. Three distinctive matches
    // must then agree to within four points on the decimated output clock.
    const bool filteredPickup=lead.corr>=.92f && lead.margin>=.18f &&
        second.corr>=.25f && second.margin>=.13f && secondContribution>=.004f &&
        secondContribution*energy/analysisFrames>1.e-7f &&
        std::fabs(lead.leadSeconds-second.leadSeconds)<=4./sampleRate;
    const bool coherentFit = (((lead.corr>=.57f && second.corr>=.49f && secondContribution>=.08f) ||
        quietDistinctFit) && lead.explained+secondContribution>=.57f) || quietAlignedFit || quietPickup || filteredPickup;
    const double sharedLead=(lead.leadSeconds+second.leadSeconds)*.5;
    return @{@"soloSource":@(lead.corr>.96f && lead.margin>.20f && secondContribution<.003f ? decks[primary].identity : 0),
        @"matched":@(overlap), @"sharedLeadMatch":@(leadAgreement), @"sharedLeadSeconds":@(sharedLead),
        @"coherentFit":@(coherentFit), @"quietAlignedFit":@(quietAlignedFit || quietPickup || filteredPickup),
        @"sourceLeads":primary<secondary ? @[@(lead.leadSeconds), @(second.leadSeconds)] : @[@(second.leadSeconds), @(lead.leadSeconds)],
        @"primarySource":@(decks[primary].identity), @"primaryContribution":@(lead.explained),
        @"primaryCorrelation":@(lead.corr), @"primaryMargin":@(lead.margin),
        @"secondCorrelation":@(second.corr), @"secondMargin":@(second.margin),
        @"secondContribution":@(secondContribution), @"audioEpoch":@(epoch),
        @"sourceIDs":@[@(decks[std::min(primary,secondary)].identity),@(decks[std::max(primary,secondary)].identity)], @"audioHostTicks":[NSString stringWithFormat:@"%llu",(unsigned long long)mixed.ticks]};
}

bool enterIfArmed() {
    if (!armed.load(std::memory_order_relaxed)) return false;
    if (lock.test_and_set(std::memory_order_acquire)) {
        ++gaps;
        return false;
    }
    if (armed.load(std::memory_order_relaxed)) return true;
    lock.clear(std::memory_order_release);
    return false;
}
}

void SGMixAudioWitnessSource(uintptr_t source, const float *pcm, size_t frames, uint64_t ticks) {
    if (!pcm || !source || !frames || frames>8192 || !enterIfArmed()) return;
    AudioStream *slot=nullptr,*oldest=&sources[0];
    for (auto &stream:sources) {
        if (stream.key==source) { slot=&stream; break; }
        if (stream.ticks<oldest->ticks) oldest=&stream;
    }
    if (!slot) {
        slot=oldest;
        resetStream(*slot);
        slot->key=source;
        slot->identity=++nextSourceIdentity;
    }
    append(*slot,pcm,pcm+1,2,frames,ticks);
    lock.clear(std::memory_order_release);
}

void SGMixAudioWitnessOutput(uint64_t epoch,double rate,uint64_t ticks,UInt32 frames,UInt32 formatFlags,
    UInt32 channels,UInt32 stride,OSStatus status,AudioUnitRenderActionFlags renderFlags,const AudioBufferList *data) {
    if (!SGMixAudioWitnessSupportsRate(rate) || !frames || frames>8192 || status!=noErr || renderFlags&kAudioUnitRenderAction_OutputIsSilence ||
        channels!=2 || !(formatFlags&kAudioFormatFlagIsFloat) || !data) return;
    const bool planar=(formatFlags&kAudioFormatFlagIsNonInterleaved)!=0;
    if ((planar && data->mNumberBuffers!=2) || (!planar && data->mNumberBuffers!=1) ||
        stride!=(planar?4:8) || data->mBuffers[0].mDataByteSize<stride*frames ||
        (planar && data->mBuffers[1].mDataByteSize<stride*frames)) return;
    const auto *left=static_cast<const float *>(data->mBuffers[0].mData);
    const auto *right=planar ? static_cast<const float *>(data->mBuffers[1].mData) : left ? left+1 : nullptr;
    if (!left || !right || !enterIfArmed()) return;
    if (epoch!=outputEpoch || rate!=outputRate) { outputEpoch=epoch; outputRate=rate; resetStream(output); }
    latestOutputEpoch.store(epoch,std::memory_order_release);
    append(output,left,right,planar?1:2,frames,ticks,rate/sampleRate);
    lock.clear(std::memory_order_release);
}

void SGMixAudioWitnessStart(void) {
    @synchronized (NSProcessInfo.processInfo) {
        SGMixAudioWitnessStop();
        static dispatch_once_t clockOnce;
        dispatch_once(&clockOnce,^{
            mach_timebase_info_data_t timebase={};
            if (mach_timebase_info(&timebase)==KERN_SUCCESS && timebase.denom)
                secondsPerTick=static_cast<double>(timebase.numer)/timebase.denom/1.e9;
        });
        if (!secondsPerTick) return;
        if (lock.test_and_set(std::memory_order_acquire)) return;
        for (auto &deck:sources) { resetStream(deck); deck.key=0; }
        resetStream(output);
        outputEpoch=nextSourceIdentity=0;
        latestOutputEpoch.store(0,std::memory_order_release);
        gaps.store(0);
#if SG_DRIVER
        history=[NSMutableArray array];
        snapshot=nil;
#endif
        confirmedTicks=confirmedEpoch=soloIncomingTicks=dominanceTicks=0;
        dominance=0;
        __block int lastDirection=0;
        __block uint64_t lastDirectionTicks=0;
        const auto token=++generation;
        armed.store(true,std::memory_order_release);
        lock.clear(std::memory_order_release);
        timer=dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,0,dispatch_get_global_queue(QOS_CLASS_UTILITY,0));
        // The observed high-confidence overlap can be shorter than two 200 ms
        // evaluations. Keep the analysis window and gates, but sample it more often.
        dispatch_source_set_timer(timer,DISPATCH_TIME_NOW,100*NSEC_PER_MSEC,10*NSEC_PER_MSEC);
        __block uint64_t previousTicks=0, previousEpoch=0;
        __block NSArray *previousSources=nil;
        __block uint64_t precedingLeadTicks=0, precedingLeadEpoch=0;
        __block double precedingSharedLead=0;
        __block NSArray *precedingLeadSources=nil;
        __block uint64_t fitTicks=0, fitEpoch=0;
        __block NSArray *fitSources=nil, *fitLeads=nil;
        __block unsigned fitWindows=0;
        __block bool precedingQuietAlignedFit=false;
        __block uint64_t outgoingSource=0, incomingSource=0, previousSolo=0, previousSoloTicks=0, soloEpoch=0;
        dispatch_source_set_event_handler(timer,^{
            auto result=evaluate(token);
            uint64_t ticks=[result[@"audioHostTicks"] longLongValue], epoch=[result[@"audioEpoch"] unsignedLongLongValue];
            NSArray *sourceIDs=result[@"sourceIDs"];
            BOOL confirmed=NO;
            if ([result[@"matched"] boolValue] && ticks && epoch && sourceIDs.count==2) {
                double interval=ticks>=previousTicks ? seconds(ticks-previousTicks) : -1;
                BOOL sameSources=epoch==previousEpoch && [previousSources isEqual:sourceIDs];
                // Steep filter or level changes can hide one source for individual
                // windows. Require distinct strong fits close to each other and
                // attached to the same two still-live source streams and output.
                if (sameSources && interval>=0 && interval<.075) return;
                confirmed=sameSources && interval>=.075 && interval<=.70;
                previousTicks=ticks;
                previousEpoch=epoch;
                previousSources=sourceIDs;
            }
            if ([result[@"sharedLeadMatch"] boolValue] && ticks && epoch && sourceIDs.count==2) {
                const double lead=[result[@"sharedLeadSeconds"] doubleValue];
                const double age=ticks>=precedingLeadTicks ? seconds(ticks-precedingLeadTicks) : -1;
                if (age>=.075 && age<=.35 && epoch==precedingLeadEpoch &&
                    [precedingLeadSources isEqual:sourceIDs] && std::fabs(lead-precedingSharedLead)<=.035)
                    confirmed=YES;
                if (age>=.075 || age<0 || !precedingLeadTicks || epoch!=precedingLeadEpoch) {
                    precedingLeadTicks=ticks;
                    precedingLeadEpoch=epoch;
                    precedingSharedLead=lead;
                    precedingLeadSources=sourceIDs;
                }
            }
            // A resonant or repetitive passage can leave ambiguous peaks in
            // one window. Require time-consistent fits for both decks across
            // three distinct output windows before using this weaker fit.
            if ([result[@"coherentFit"] boolValue] && ticks && epoch && sourceIDs.count==2) {
                NSArray *leads=result[@"sourceLeads"];
                double age=ticks>=fitTicks ? seconds(ticks-fitTicks) : -1;
                if (!fitTicks || age>=.075 || age<0 || epoch!=fitEpoch || ![fitSources isEqual:sourceIDs]) {
                    bool quietAlignedFit = [result[@"quietAlignedFit"] boolValue];
                    const double tolerance = quietAlignedFit && precedingQuietAlignedFit ? .025 : .012;
                    BOOL continuous=age>=.075 && age<=.22 && epoch==fitEpoch && [fitSources isEqual:sourceIDs] &&
                        std::fabs([leads[0] doubleValue]-[fitLeads[0] doubleValue])<=tolerance &&
                        std::fabs([leads[1] doubleValue]-[fitLeads[1] doubleValue])<=tolerance;
                    fitWindows=continuous ? std::min(fitWindows+1,3u) : 1;
                    fitTicks=ticks; fitEpoch=epoch; fitSources=sourceIDs; fitLeads=leads;
                    precedingQuietAlignedFit = quietAlignedFit;
                    confirmed=confirmed || fitWindows>=3;
                }
            } else {
                fitWindows=0; fitTicks=0;
            }
            @synchronized (NSProcessInfo.processInfo) {
                if (token==generation && armed.load(std::memory_order_relaxed)) {
#if SG_DRIVER
                    NSMutableDictionary *next=[result mutableCopy];
                    next[@"confirmed"]=@(confirmed);
                    snapshot=next;
                    if (history.count == 200) [history removeObjectAtIndex:0];
                    [history addObject:next];
#endif
                    if (ticks && epoch) {
                        if (soloEpoch!=epoch) {
                            outgoingSource=incomingSource=previousSolo=previousSoloTicks=soloIncomingTicks=0;
                            soloEpoch=epoch;
                            dominanceTicks=lastDirectionTicks=0;
                            dominance=lastDirection=0;
                        }
                        uint64_t solo=[result[@"soloSource"] unsignedLongLongValue];
                        bool sustained=solo && solo==previousSolo && ticks>previousSoloTicks &&
                            seconds(ticks-previousSoloTicks)>=.075 && seconds(ticks-previousSoloTicks)<=.30;
                        if (sustained && !outgoingSource && !confirmed && confirmedEpoch!=epoch)
                            outgoingSource=solo;
                        if (confirmed && outgoingSource && [sourceIDs containsObject:@(outgoingSource)]) {
                            for (NSNumber *source in sourceIDs)
                                if (source.unsignedLongLongValue!=outgoingSource) incomingSource=source.unsignedLongLongValue;
                        }
                        // Compare the two estimated contributions to the actual output,
                        // not the gain instructions or the source decoder levels.
                        if (confirmed && outgoingSource && incomingSource &&
                            [sourceIDs containsObject:@(incomingSource)] && [sourceIDs containsObject:@(outgoingSource)]) {
                            uint64_t lead=[result[@"primarySource"] unsignedLongLongValue];
                            float primary=[result[@"primaryContribution"] floatValue];
                            float secondary=[result[@"secondContribution"] floatValue];
                            double gap=ticks>lastDirectionTicks ? seconds(ticks-lastDirectionTicks) : 0;
                            int direction=primary>secondary*1.08f ? (lead==incomingSource ? 1 : -1) : 0;
                            if (direction && direction==lastDirection && gap>=.075 && gap<=.30) {
                                dominance=direction;
                                dominanceTicks=ticks;
                            }
                            lastDirection=direction;
                            lastDirectionTicks=ticks;
                        }
                        if (sustained && solo==incomingSource && confirmedEpoch==epoch) soloIncomingTicks=ticks;
                        previousSolo=solo;
                        previousSoloTicks=ticks;
                    }
                    if (confirmed) {
                        soloIncomingTicks=0;
                        confirmedTicks=ticks;
                        confirmedEpoch=epoch;
                    }
                }
            }
        });
        dispatch_resume(timer);
    }
}

BOOL SGMixAudioWitnessIsArmed(void) { return armed.load(std::memory_order_relaxed); }

void SGMixAudioWitnessStop(void) {
    @synchronized (NSProcessInfo.processInfo) {
        armed.store(false,std::memory_order_release);
        if (timer) dispatch_source_cancel(timer);
        timer=nil;
    }
}

int SGMixAudioWitnessDominance(uint64_t audioEpoch) {
    @synchronized (NSProcessInfo.processInfo) {
        uint64_t now=mach_absolute_time();
        if (!audioEpoch || audioEpoch!=confirmedEpoch || !armed.load(std::memory_order_acquire) ||
            latestOutputEpoch.load(std::memory_order_acquire)!=audioEpoch || !dominanceTicks ||
            dominanceTicks>now || seconds(now-dominanceTicks)>.40 || soloIncomingTicks>confirmedTicks) return 0;
        return dominance;
    }
}

BOOL SGMixAudioWitnessIncomingSolo(uint64_t audioEpoch) {
    @synchronized (NSProcessInfo.processInfo) {
        return audioEpoch && audioEpoch==confirmedEpoch && soloIncomingTicks>confirmedTicks &&
            audioEpoch==latestOutputEpoch.load(std::memory_order_acquire) && armed.load(std::memory_order_acquire);
    }
}

uint64_t SGMixAudioWitnessConfirmedTicks(uint64_t audioEpoch) {
    @synchronized (NSProcessInfo.processInfo) {
        const uint64_t now=mach_absolute_time();
        return audioEpoch && audioEpoch==confirmedEpoch &&
            audioEpoch==latestOutputEpoch.load(std::memory_order_acquire) && armed.load(std::memory_order_acquire) &&
            soloIncomingTicks<=confirmedTicks && confirmedTicks && confirmedTicks<=now && seconds(now-confirmedTicks)<=.70 ? confirmedTicks : 0;
    }
}

#if SG_DRIVER
void SGMixAudioWitnessResetTrace(void) {
    @synchronized (NSProcessInfo.processInfo) {
        [history removeAllObjects];
        snapshot=nil;
        gaps.store(0);
    }
}

NSDictionary *SGMixAudioWitnessStatus(void) {
    @synchronized (NSProcessInfo.processInfo) {
        return @{@"armed":@(armed.load()), @"gaps":@(gaps.load()), @"latest":snapshot ?: @{},
            @"evaluations":[history copy] ?: @[]};
    }
}

#endif
