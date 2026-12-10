#import "SGAutoDJPlaybackSettings.h"
#include <stdint.h>
#include <string.h>

typedef struct { const uint8_t *bytes; NSUInteger length,cursor; NSUInteger *budget; BOOL bad; } PSReader;
typedef struct { uint32_t number; unsigned wire; uint64_t integer; const uint8_t *bytes; NSUInteger length; } PSField;
static BOOL PSError(NSString **error, NSString *message) { if(error)*error=message;return NO; }
static BOOL PSVarint(PSReader *r,uint64_t *value) {
    *value=0;
    for(unsigned i=0;i<10;++i){
        if(r->cursor==r->length){r->bad=YES;return NO;}
        uint8_t b=r->bytes[r->cursor++];if(i==9&&b>1){r->bad=YES;return NO;}
        *value|=(uint64_t)(b&127)<<(7*i);if(!(b&128))return YES;
    }
    r->bad=YES;return NO;
}
static BOOL PSNext(PSReader *r,PSField *f) {
    if(r->bad||r->cursor==r->length)return NO;
    uint64_t key,length=0;
    if(!*r->budget||!PSVarint(r,&key)||!(key>>3)||(key>>3)>0x1fffffff){r->bad=YES;return NO;}
    --*r->budget;*f=(PSField){.number=(uint32_t)(key>>3),.wire=key&7};
    switch(f->wire){
        case 0:return PSVarint(r,&f->integer);
        case 1:length=8;break;
        case 2:if(!PSVarint(r,&length))return NO;break;
        case 5:length=4;break;
        default:r->bad=YES;return NO;
    }
    if(length>r->length-r->cursor){r->bad=YES;return NO;}
    f->bytes=r->bytes+r->cursor;f->length=(NSUInteger)length;r->cursor+=f->length;return YES;
}
static BOOL PSInt32(uint64_t u,int32_t *value) {
    if(u>UINT32_MAX&&u<UINT64_C(0xffffffff80000000))return NO;
    uint32_t low=(uint32_t)u;memcpy(value,&low,4);return YES;
}
static BOOL PSUTF8(PSField f) {
    return [[NSString alloc]initWithBytes:f.bytes length:f.length encoding:NSUTF8StringEncoding]!=nil;
}
// Content settings are unrelated to this adapter, but validate their known wire types instead
// of interpreting malformed content-settings bytes as a successful UserSettings response.
static BOOL PSContent(PSField message,NSUInteger *budget) {
    PSReader r={message.bytes,message.length,0,budget,NO};PSField f;
    while(PSNext(&r,&f)){
        if(f.number==3){if(f.wire!=5)return NO;}
        else if(f.number==4||f.number==8){if(f.wire!=0||f.integer>1)return NO;}
        else if(f.number==5){int32_t value;if(f.wire!=0||!PSInt32(f.integer,&value))return NO;}
        else if(f.number==21){if(f.wire!=2||!PSUTF8(f))return NO;}
    }
    return !r.bad;
}
static BOOL PSContentEntry(PSField message,NSUInteger *budget) {
    PSReader r={message.bytes,message.length,0,budget,NO};PSField f;
    while(PSNext(&r,&f)){
        if(f.number==1){if(f.wire!=2||!PSUTF8(f))return NO;}
        else if(f.number==2){if(f.wire!=2||!PSContent(f,budget))return NO;}
    }
    return !r.bad;
}
static BOOL PSUser(PSField message,NSUInteger *budget,NSMutableDictionary *values) {
    PSReader r={message.bytes,message.length,0,budget,NO};PSField f;
    while(PSNext(&r,&f)){
        if(f.number==6||f.number==9||f.number==10){
            if(f.wire!=0||f.integer>1)return NO;
            if(f.number==9)values[@"gapless"]=@(f.integer!=0);
            else if(f.number==10)values[@"crossfade"]=@(f.integer!=0);
        }else if(f.number==11){
            int32_t milliseconds;
            if(f.wire!=0||!PSInt32(f.integer,&milliseconds)||milliseconds<0||milliseconds>12000)return NO;
            values[@"crossfadeDurationMs"]=@(milliseconds);
        }else if(f.number==22||f.number==23){if(f.wire!=2||!PSUTF8(f))return NO;}
    }
    return !r.bad;
}
static void PSPut(NSMutableData *data,uint64_t value) {
    do{uint8_t b=value&127;value>>=7;if(value)b|=128;[data appendBytes:&b length:1];}while(value);
}
static void PSMessage(NSMutableData *data,unsigned field,NSData *value) {
    PSPut(data,(uint64_t)field*8+2);PSPut(data,value.length);[data appendData:value];
}
NSData *SGAutoDJPlaybackSettingsGetRequest(void) {
    // GetSettingsRequest: requested_setting_fields=GAPLESS9,CROSSFADE10,DURATION11;
    // include_user_settings=true. Unpacked repeated enums match the observed native request.
    static const uint8_t bytes[]={8,9,8,10,8,11,24,1};
    return [NSData dataWithBytes:bytes length:sizeof(bytes)];
}
NSData *SGAutoDJPlaybackSettingsSetRequest(BOOL crossfade,NSInteger durationMs,NSString **error) {
    if(error)*error=nil;
    if(durationMs<0||durationMs>12000){PSError(error,@"Crossfade duration must be 0..12000 milliseconds");return nil;}
    NSMutableData *request=[NSMutableData data];
    for(unsigned i=0;i<2;++i){
        NSMutableData *value=[NSMutableData data],*update=[NSMutableData data];
        PSPut(value,i==0?16:24);PSPut(value,i==0?(crossfade?1:0):(uint64_t)durationMs);
        PSPut(update,8);PSPut(update,i==0?10:11);PSMessage(update,2,value);
        PSMessage(request,1,update);
    }
    return request;
}
NSData *SGAutoDJPlaybackSettingsSetRequestWithGapless(BOOL crossfade,NSInteger durationMs,NSNumber *gapless,NSString **error) {
    if(error)*error=nil;
    if(gapless){
        const char *type=[gapless isKindOfClass:NSNumber.class]?gapless.objCType:NULL;
        if(!type||!type[0]||type[1]||!strchr("cCsSiIlLqQB",type[0])||
           !([gapless isEqualToNumber:@0]||[gapless isEqualToNumber:@1])){
            PSError(error,@"Gapless must be an integral NSNumber 0 or 1");return nil;
        }
    }
    NSData *base=SGAutoDJPlaybackSettingsSetRequest(crossfade,durationMs,error);
    if(!base||!gapless)return base;
    NSMutableData *request=[base mutableCopy],*value=[NSMutableData data],*update=[NSMutableData data];
    PSPut(value,16);PSPut(value,gapless.boolValue?1:0);
    PSPut(update,8);PSPut(update,9);PSMessage(update,2,value);PSMessage(request,1,update);
    return request;
}
NSDictionary *SGAutoDJPlaybackSettingsDecodeResponse(NSData *response,NSString **error) {
    if(error)*error=nil;
    if(![response isKindOfClass:NSData.class]||response.length>64*1024){
        PSError(error,@"Invalid playback settings response size or type");return nil;
    }
    NSUInteger budget=4096;PSReader r={response.bytes,response.length,0,&budget,NO};PSField f;BOOL present=NO;
    NSMutableDictionary *values=[@{@"gapless":NSNull.null,@"crossfade":NSNull.null,@"crossfadeDurationMs":NSNull.null}mutableCopy];
    while(PSNext(&r,&f)){
        if(f.number==1){if(f.wire!=2||!PSContentEntry(f,&budget)){r.bad=YES;break;}}
        else if(f.number==2){
            if(f.wire!=2||!PSUser(f,&budget,values)){r.bad=YES;break;}
            present=YES;
        }
    }
    if(r.bad){PSError(error,@"Malformed playback settings protobuf or duration outside 0..12000 milliseconds");return nil;}
    values[@"userSettingsPresent"]=@(present);
    values[@"complete"]=@(present&&values[@"gapless"]!=NSNull.null&&values[@"crossfade"]!=NSNull.null&&values[@"crossfadeDurationMs"]!=NSNull.null);
    return [values copy];
}
