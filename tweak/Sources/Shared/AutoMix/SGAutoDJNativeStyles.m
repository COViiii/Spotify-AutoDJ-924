#import "SGAutoDJNativeStyles.h"
#include <math.h>
#include <string.h>

// Embedded transition.proto descriptor plus Swift RawRepresentable witnesses:
// FX raw identity: 1077601E4 -> 1063812F0 ->10858E854.
// Filter raw identity:105EC9634 ->1063812F0. Loop map:107416A80 ->1023FA524,
// table109DBE89C = {0,1,2,3,4,5,8}. Native ID lookup109926F80 owns the DSP curves.
typedef struct { const uint8_t *p; NSUInteger n,c; BOOL bad; NSUInteger *budget; } NSWire;
typedef struct { unsigned num,wire; uint64_t u; const uint8_t *p; NSUInteger n,start,end; } NSField;
static BOOL NSVar(NSWire *r,uint64_t *u) {
    *u=0; for(unsigned i=0;i<10;i++) { if(r->c==r->n){r->bad=YES;return NO;}
        uint8_t b=r->p[r->c++];if(i==9&&b>1){r->bad=YES;return NO;}
        *u|=(uint64_t)(b&127)<<(i*7);if(!(b&128))return YES; }
    r->bad=YES;return NO;
}
static BOOL NSNext(NSWire *r,NSField *f) {
    if(r->bad||r->c==r->n)return NO;
    if(!*r->budget){r->bad=YES;return NO;}--*r->budget;
    uint64_t key,len=0;NSUInteger start=r->c;
    if(!NSVar(r,&key)||!(key>>3)||(key>>3)>0x1fffffff){r->bad=YES;return NO;}
    *f=(NSField){.num=(unsigned)(key>>3),.wire=key&7,.start=start};
    switch(f->wire){case 0:if(!NSVar(r,&f->u))return NO;f->end=r->c;return YES;
        case 1:len=8;break;case 5:len=4;break;case 2:if(!NSVar(r,&len))return NO;break;
        default:r->bad=YES;return NO;}
    if(len>r->n-r->c){r->bad=YES;return NO;}f->p=r->p+r->c;f->n=(NSUInteger)len;r->c+=f->n;f->end=r->c;return YES;
}
static double NSNumericValue(NSField f) {
    uint64_t u=0;for(NSUInteger i=0;i<f.n;i++)u|=(uint64_t)f.p[i]<<(8*i);
    if(f.n==4){uint32_t v=(uint32_t)u;float a;memcpy(&a,&v,4);return a;}
    double a;memcpy(&a,&u,8);return a;
}
static BOOL NSInt32(uint64_t u) {
    return u<=UINT32_MAX || u>=UINT64_C(0xffffffff80000000);
}
// kind: 0 point,1 curve,2 curves,3 EQ overrides,4 filter overrides,5 FX overrides,
// 6 style ID,7 block sequence,8 block. Unknown fields are preserved but prevent variants.
static BOOL NSValidate(const uint8_t *p,NSUInteger n,int kind,NSUInteger *budget,BOOL *known,uint32_t *styleID) {
    NSWire r={p,n,0,NO,budget};NSField f;uint64_t seen=0;
    while(NSNext(&r,&f)) {
        unsigned wire=99;int child=-1;BOOL repeated=NO;
        switch(kind){
            case 0:if(f.num<=2)wire=1;break;
            case 1:if(f.num==1){wire=2;child=0;repeated=YES;}else if(f.num<=3)wire=1;break;
            case 2:if(f.num==1){wire=2;child=1;repeated=YES;}else if(f.num==3||f.num==4)wire=1;break;
            case 3:case 4:case 5:if(f.num<=3){wire=2;child=2;}break;
            case 6:if(f.num==1)wire=0;break;
            case 7:if(f.num==1){wire=2;child=8;repeated=YES;}break;
            case 8:if(f.num==1)wire=0;else if(f.num<=4)wire=5;break;
        }
        if(wire==99){*known=NO;continue;}
        uint64_t bit=UINT64_C(1)<<f.num;
        if(f.wire!=wire||(!repeated&&(seen&bit)))return NO;seen|=bit;
        if((wire==1||wire==5)&&!isfinite(NSNumericValue(f)))return NO;
        if(kind==6&&f.num==1){if(!NSInt32(f.u))return NO;
            if((uint32_t)f.u>INT32_MAX)*known=NO;if(styleID)*styleID=(uint32_t)f.u;}
        if(kind==8&&f.num==1&&f.u!=1)*known=NO;
        if(child>=0&&!NSValidate(f.p,f.n,child,budget,known,NULL))return NO;
    }
    return !r.bad;
}
// Called only after full validation. A family needs at least one actual point;
// an empty wrapper, AutomationCurves, or point-free curve is not an effect capability.
static BOOL NSCurvesHavePoints(NSField curves,NSUInteger *budget) {
    NSWire r={curves.p,curves.n,0,NO,budget};NSField curve;
    while(NSNext(&r,&curve))if(curve.num==1&&curve.wire==2){
        NSWire q={curve.p,curve.n,0,NO,budget};NSField point;
        while(NSNext(&q,&point))if(point.num==1&&point.wire==2)return YES;
    }
    return NO;
}
static uint32_t NSObservedFX(NSField wrapper) {
    NSUInteger budget=16384;NSWire r={wrapper.p,wrapper.n,0,NO,&budget};NSField child;uint32_t mask=0;
    while(NSNext(&r,&child))if(child.num>=1&&child.num<=3&&child.wire==2&&NSCurvesHavePoints(child,&budget))
        mask|=child.num==2?SGAutoDJEffectReverb:SGAutoDJEffectEcho;
    return mask;
}
static void NSPut(NSMutableData *d,uint64_t u) {
    uint8_t b[10];unsigned n=0;do{b[n]=(uint8_t)(u&127);u>>=7;if(u)b[n]|=128;n++;}while(u);
    [d appendBytes:b length:n];
}
static void NSPutFloat(NSMutableData *data,unsigned field,float value) {
    NSPut(data,((uint64_t)field<<3)|5);uint32_t u;memcpy(&u,&value,4);
    uint8_t bytes[4];for(unsigned i=0;i<4;++i)bytes[i]=(uint8_t)(u>>(8*i));[data appendBytes:bytes length:4];
}
static void NSPutMessage(NSMutableData *data,unsigned field,NSData *message) {
    NSPut(data,((uint64_t)field<<3)|2);NSPut(data,message.length);[data appendData:message];
}
static uint32_t NSFilter(uint32_t i,BOOL *known) {
    if(i>15){*known=NO;return 0;}if(!i)return 0;
    if(i==1||i==8)return SGAutoDJEffectEcho;
    if(i==2)return SGAutoDJEffectReverb;
    if(i==3||i==4||i==15){*known=NO;return i==4?SGAutoDJEffectReverb:0;} // riser/noise not represented by policy
    uint32_t m=SGAutoDJEffectFilter;
    if(i>=9&&i<=13)m|=SGAutoDJEffectUnderwater;return m;
}
static uint32_t NSFX(uint32_t i,BOOL *known) {
    if(i>11){*known=NO;return 0;}if(!i)return 0;
    return i<=3?SGAutoDJEffectReverb:SGAutoDJEffectEcho; // delay is same restricted policy family
}
static uint32_t NSLoop(uint32_t i,BOOL *known) {
    if(i>5&&i!=8){*known=NO;return 0;}if(!i)return 0;
    return SGAutoDJEffectLoop|((i==5||i==8)?SGAutoDJEffectStutter:0);
}
typedef struct { uint32_t volume,eq,filter,fx,jogwheel,loop; } NSNativeStyles;
static NSNativeStyles NSBaseStyles(uint32_t preset,BOOL *known) {
    // Complete GetStylesForPresetId catalogue observed on Spotify9.1.90/build35.
    // Independently decoded460-byte native-styles.pb SHA256:
    // c4e2c9c2ae543bb136b3a1ac49d5217f263677dc2d3efea3e5f23ca3a4a569c4.
    // Columns: volume,EQ,filterFX,FX,jogwheel,loop. Enum names are not a substitute
    // for this provider composition (e.g. simpleFade1 uses crossShape6+bassSwap4).
    static const NSNativeStyles catalogue[] = {
        {0,0,0,0,0,0},
        {6,4,0,0,0,0}, {7,1,0,0,0,0}, {7,10,13,0,0,0},
        {5,4,7,0,0,0}, {9,4,6,0,0,0}, {7,10,13,0,0,0},
        {5,7,0,0,0,0}, {9,4,6,0,0,0}, {10,4,5,0,0,0},
        {7,4,7,0,0,0}, {1,0,0,0,0,0}, {1,0,0,0,0,0},
        {1,0,0,0,0,0}, {1,0,0,0,0,0}, {1,0,0,0,0,0},
        {9,10,0,0,0,0}, {7,4,11,0,0,0}, {9,4,10,0,0,0},
        {7,4,11,0,0,0}, {9,10,14,5,0,0}, {9,10,14,3,0,0},
        {6,4,0,1,0,0}
    };
    if(!preset||preset>=sizeof(catalogue)/sizeof(catalogue[0])){*known=NO;return catalogue[0];}
    return catalogue[preset];
}
static uint32_t NSEq(uint32_t style,BOOL *known) {
    if(!(style<=4||(style>=7&&style<=15)))*known=NO;
    return style?SGAutoDJEffectEQ:0;
}
static NSDictionary *NSEntry(NSData *p,uint32_t effects,NSString *name,BOOL known,uint32_t outgoing,NSNativeStyles styles,BOOL catalogueShape) {
    return @{@"preset":p,@"effects":@(effects),@"variant":name,@"knownPreset":@(known),
        @"volumeStyleID":@(styles.volume),@"eqStyleID":@(styles.eq),
        @"filterStyleID":@(styles.filter),@"fxStyleID":@(styles.fx),@"loopStyleID":@(styles.loop),
        @"catalogueShapeOnly":@(catalogueShape),
        @"outgoingOnlyEffects":@(outgoing),@"rhythmEffectBeats":@0,
        @"rhythmEffectSpanFraction":@((effects&(SGAutoDJEffectLoop|SGAutoDJEffectStutter))?1:0),
        @"rhythmEffectFullSpan":@((effects&(SGAutoDJEffectLoop|SGAutoDJEffectStutter))!=0)};
}
static NSArray<NSDictionary *> *NSVariants(NSData *preset,BOOL beatmatched,NSInteger bars,BOOL audible,NSString **error) {
    if(error)*error=nil;
    if(![preset isKindOfClass:NSData.class]||preset.length>256*1024){if(error)*error=@"Invalid native preset size or type";return nil;}
    NSUInteger budget=16384;NSWire r={preset.bytes,preset.length,0,NO,&budget};NSField f;uint64_t seen=0;
    uint32_t pid=0,type=0,ids[18]={0};BOOL known=YES,hasExplicitCurves=NO;
    uint32_t explicitEffects=0,fxOutObserved=0,fxInObserved=0;
    NSMutableArray<NSDictionary *> *fields=[NSMutableArray array];
    while(NSNext(&r,&f)){
        if(f.num<=17){uint64_t bit=UINT64_C(1)<<f.num;if(seen&bit){r.bad=YES;break;}seen|=bit;
            unsigned expected=f.num<=2?0:2;if(f.wire!=expected){r.bad=YES;break;}
            if(f.num<=2){if(!NSInt32(f.u)){r.bad=YES;break;}if(f.num==1)pid=(uint32_t)f.u;else type=(uint32_t)f.u;}
            else {
                int kind=6;if(f.num==6||f.num==7)kind=2;else if(f.num==8||f.num==9)kind=3;
                else if(f.num==10||f.num==11)kind=4;else if(f.num==13||f.num==14)kind=5;else if(f.num==17)kind=7;
                if(!NSValidate(f.p,f.n,kind,&budget,&known,&ids[f.num])){r.bad=YES;break;}
                if(f.num==8||f.num==9)explicitEffects|=SGAutoDJEffectEQ;
                if(f.num==10||f.num==11){explicitEffects|=SGAutoDJEffectFilter|SGAutoDJEffectUnderwater;known=NO;} // noise/mode unclassified
                if((f.num>=6&&f.num<=11)||f.num==13||f.num==14)hasExplicitCurves=YES;
                if(f.num==13)fxOutObserved=NSObservedFX(f);
                if(f.num==14)fxInObserved=NSObservedFX(f);
                if(f.num==17)explicitEffects|=SGAutoDJEffectLoop|SGAutoDJEffectStutter;
            }
        }else known=NO;
        [fields addObject:@{@"number":@(f.num),@"raw":[preset subdataWithRange:NSMakeRange(f.start,f.end-f.start)]}];
    }
    if(r.bad||!(seen&2)||!(seen&4)||type<1||type>4){if(error)*error=@"Malformed native preset or unsupported type";return nil;}
    NSNativeStyles base=NSBaseStyles(pid,&known),effective=base;
    // Native105DBDDD0..105DBDE48 replaces each provider style only on optional
    // PRESENT, including explicitid0/NONE. Empty proto3 ID messages also mean0.
    if(seen&(UINT64_C(1)<<3))effective.volume=ids[3];
    if(seen&(UINT64_C(1)<<4))effective.eq=ids[4];
    if(seen&(UINT64_C(1)<<5))effective.filter=ids[5];
    if(seen&(UINT64_C(1)<<12))effective.fx=ids[12];
    if(seen&(UINT64_C(1)<<15))effective.jogwheel=ids[15];
    if(seen&(UINT64_C(1)<<16))effective.loop=ids[16];
    if(effective.volume>13)known=NO;
    if(effective.jogwheel)known=NO; // no jogwheel policy capability or synthesis
    uint32_t filterEffects=NSFilter(effective.filter,&known);
    uint32_t fxEffects=NSFX(effective.fx,&known);
    uint32_t effects=NSEq(effective.eq,&known)|filterEffects|fxEffects|
        NSLoop(effective.loop,&known)|explicitEffects|fxOutObserved|fxInObserved;
    uint32_t outgoing=0;
    // Keep the prior explicit, independently verified outgoing-style contract;
    // a complete family catalogue alone does not establish every per-deck span.
    if((seen&(UINT64_C(1)<<5))&&(effective.filter==6||effective.filter==10)&&!(seen&(UINT64_C(1)<<11)))
        outgoing|=filterEffects;
    uint32_t outgoingFX=fxOutObserved;
    if((seen&(UINT64_C(1)<<12))&&effective.fx&&effective.fx<=11)outgoingFX|=fxEffects;
    uint32_t unresolvedFXSide=(seen&(UINT64_C(1)<<12))?0:NSFX(base.fx,&known);
    outgoing|=outgoingFX&~fxInObserved&~unresolvedFXSide&~filterEffects;
    if((seen&(UINT64_C(1)<<16))&&effective.loop&&!(seen&(UINT64_C(1)<<17)))
        outgoing|=NSLoop(effective.loop,&known);
    // Native numeric composition establishes families, not general deck exclusivity.
    NSMutableArray *out=[NSMutableArray arrayWithObject:NSEntry(preset,effects,@"native-original",known,outgoing,effective,!hasExplicitCurves)];
    // Only simple shape bases are extended; never stack synthetic variants over existing FX.
    uint32_t intrusive=SGAutoDJEffectLoop|SGAutoDJEffectStutter|SGAutoDJEffectReverb|SGAutoDJEffectEcho|SGAutoDJEffectFilter;
    if(!known||hasExplicitCurves||(pid!=1&&pid!=11&&!(audible&&pid==2))||(effects&intrusive)||ids[15]||!pid)return out;
    if(((pid==1||pid==2)&&type!=1&&type!=3)||(pid==11&&type!=2&&type!=4))return out;
    BOOL cut=type==2||type==4;
    NSArray *specs=@[@[@12,@(cut?2:3),@"native-reverb-out",@(SGAutoDJEffectReverb)],
        @[@12,@(cut?4:5),@"native-echo-out",@(SGAutoDJEffectEcho)],
        @[@5,@6,@"native-filter-out",@(SGAutoDJEffectFilter)],
        @[@5,@10,@"native-lowpass-out-underwater",@(SGAutoDJEffectFilter|SGAutoDJEffectUnderwater)],
        @[@16,@1,@"native-loop-two-beat",@(SGAutoDJEffectLoop)],
        @[@16,@2,@"native-loop-four-beat",@(SGAutoDJEffectLoop)],
        @[@16,@8,@"native-loop-one-beat-stutter",@(SGAutoDJEffectLoop|SGAutoDJEffectStutter)],
        @[@16,@5,@"native-loop-halving-end-stutter",@(SGAutoDJEffectLoop|SGAutoDJEffectStutter)]];
    for(NSArray *spec in specs){unsigned field=[spec[0] unsignedIntValue];
        // Keep the full-overlap gain and bass-swap curves when accenting the
        // outgoing deck. Other effects still need their own preset evidence.
        BOOL fullOverlapFilter=field==5&&[spec[1]intValue]==6&&type==3&&beatmatched&&
            bars>=4&&effective.volume==7&&effective.eq==1;
        if(pid==2&&field!=16&&!fullOverlapFilter)continue;
        if(field==16&&(!beatmatched||(type!=3&&type!=4)||bars<2||bars>32))continue;
        NSMutableData *variant=[NSMutableData data];for(NSDictionary *entry in fields)
            if([entry[@"number"] unsignedIntValue]!=field)[variant appendData:entry[@"raw"]];
        NSPut(variant,((uint64_t)field<<3)|2);NSPut(variant,2);NSPut(variant,8);NSPut(variant,[spec[1] unsignedIntValue]);
        NSNativeStyles variantStyles=effective;
        if(field==5)variantStyles.filter=[spec[1]unsignedIntValue];
        if(field==12)variantStyles.fx=[spec[1]unsignedIntValue];
        if(field==16)variantStyles.loop=[spec[1]unsignedIntValue];
        [out addObject:NSEntry(variant,effects|[spec[3] unsignedIntValue],spec[2],YES,outgoing|[spec[3] unsignedIntValue],variantStyles,YES)];
    }
    if(audible&&pid==2&&type==3&&beatmatched&&bars==4&&effective.volume==7&&effective.eq==1){
        // Actual GetLoopingBlocks66: halvingEnd5 uses 1/.5/.25 beats.
        // Native109927c64..c70 validates 0<=start<end<=1, c74..c80
        // orders blocks, c84..cd4 bounds start by beat period / A span,
        // and cdc..cf0 requires final end1. Keep the same three periods;
        // place their roll on the final bar (last quarter of four bars).
        static const float beats[]={1,.5,.25},start[]={.75,.875,.9375},end[]={.875,.9375,1};
        NSMutableData *sequence=[NSMutableData data];
        for(unsigned i=0;i<3;++i){NSMutableData *block=[NSMutableData data];NSPut(block,8);NSPut(block,1);
            NSPutFloat(block,2,beats[i]);NSPutFloat(block,3,start[i]);NSPutFloat(block,4,end[i]);NSPutMessage(sequence,1,block);}
        NSMutableData *variant=[NSMutableData data];for(NSDictionary *entry in fields)
            if([entry[@"number"]unsignedIntValue]!=16&&[entry[@"number"]unsignedIntValue]!=17)[variant appendData:entry[@"raw"]];
        const uint8_t loopID[]={8,5};NSPutMessage(variant,16,[NSData dataWithBytes:loopID length:sizeof(loopID)]);NSPutMessage(variant,17,sequence);
        NSNativeStyles variantStyles=effective;variantStyles.loop=5;
        NSMutableDictionary *entry=[NSEntry(variant,effects|SGAutoDJEffectLoop|SGAutoDJEffectStutter,@"native-stutter-last-bar",YES,
            outgoing|SGAutoDJEffectLoop|SGAutoDJEffectStutter,variantStyles,YES)mutableCopy];
        entry[@"rhythmEffectSpanFraction"]=@.25;entry[@"rhythmEffectFullSpan"]=@NO;
        entry[@"rhythmWindowEvidence"]=@"normalized-outgoing-last-bar-blocks";
        entry[@"rhythmWindowRenderVerified"]=@NO;[out addObject:entry];
    }
    return out;
}
NSArray<NSDictionary *> *SGAutoDJNativePresetVariants(NSData *preset,BOOL beatmatched,NSInteger bars,NSString **error){return NSVariants(preset,beatmatched,bars,NO,error);}
NSArray<NSDictionary *> *SGAutoDJAudibleNativePresetVariants(NSData *preset,BOOL beatmatched,NSInteger bars,NSString **error){return NSVariants(preset,beatmatched,bars,YES,error);}
