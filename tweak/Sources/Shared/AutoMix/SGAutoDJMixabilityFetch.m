#import "SGAutoDJMixabilityFetch.h"
#include <stdint.h>
#include <string.h>
typedef struct { const uint8_t *bytes; NSUInteger length, cursor; NSUInteger *budget; BOOL bad; } MFReader;
typedef struct { uint32_t number; unsigned wire; uint64_t integer; const uint8_t *bytes; NSUInteger length; } MFField;
static BOOL MFError(NSString **error, NSString *message) { if(error)*error=message; return NO; }
static BOOL MFVarint(MFReader *r, uint64_t *value) {
    *value=0;
    for(unsigned i=0;i<10;++i){
        if(r->cursor==r->length){r->bad=YES;return NO;}
        uint8_t b=r->bytes[r->cursor++];if(i==9&&b>1){r->bad=YES;return NO;}
        *value|=(uint64_t)(b&127)<<(7*i);if(!(b&128))return YES;
    }
    r->bad=YES;return NO;
}
static BOOL MFNext(MFReader *r, MFField *f) {
    if(r->bad||r->cursor==r->length)return NO;
    uint64_t key,length=0;
    if(!*r->budget||!MFVarint(r,&key)||!(key>>3)||(key>>3)>0x1fffffff){r->bad=YES;return NO;}
    --*r->budget;*f=(MFField){.number=(uint32_t)(key>>3),.wire=key&7};
    switch(f->wire){
        case 0:return MFVarint(r,&f->integer);
        case 1:length=8;break;
        case 2:if(!MFVarint(r,&length))return NO;break;
        case 5:length=4;break;
        default:r->bad=YES;return NO;
    }
    if(length>r->length-r->cursor){r->bad=YES;return NO;}
    f->bytes=r->bytes+r->cursor;f->length=(NSUInteger)length;r->cursor+=f->length;return YES;
}
static BOOL MFKnown(MFField f, unsigned wire, uint64_t *seen) {
    uint64_t bit=UINT64_C(1)<<f.number;
    if(f.wire!=wire||(*seen&bit))return NO;
    *seen|=bit;return YES;
}
static NSString *MFString(MFField f, NSUInteger limit) {
    if(f.length>limit||(f.length&&memchr(f.bytes,0,f.length)))return nil;
    return [[NSString alloc]initWithBytes:f.bytes length:f.length encoding:NSUTF8StringEncoding];
}
static BOOL MFURI(id uri) {
    if(![uri isKindOfClass:NSString.class]||[uri length]!=36||![uri hasPrefix:@"spotify:track:"])return NO;
    for(NSUInteger i=14;i<36;++i){unichar c=[uri characterAtIndex:i];
        if(!((c>='a'&&c<='z')||(c>='A'&&c<='Z')||(c>='0'&&c<='9')))return NO;}
    return YES;
}
static NSArray *MFURIs(NSArray *uris) {
    if(![uris isKindOfClass:NSArray.class]||uris.count==0||uris.count>2)return nil;
    for(id uri in uris)if(!MFURI(uri))return nil;
    return [NSOrderedSet orderedSetWithArray:uris].array;
}
static void MFPut(NSMutableData *d,uint64_t v) {
    do{uint8_t b=v&127;v>>=7;if(v)b|=128;[d appendBytes:&b length:1];}while(v);
}
static void MFBytes(NSMutableData *d,unsigned field,NSData *v){MFPut(d,(uint64_t)field*8+2);MFPut(d,v.length);[d appendData:v];}
NSData *SGAutoDJMixabilityFetchRequest(NSArray<NSString *> *uris,NSString **error) {
    if(error)*error=nil;NSArray *requested=MFURIs(uris);
    if(!requested){MFError(error,@"Mixability Fetch requires one or two Spotify track URIs");return nil;}
    // LocalBatchedEntityRequest.extension_query1; LocalExtensionQuery.kind1/URIs2.
    NSMutableData *query=[NSMutableData data],*request=[NSMutableData data];
    MFPut(query,8);MFPut(query,219);
    for(NSString *uri in requested)MFBytes(query,2,[uri dataUsingEncoding:NSUTF8StringEncoding]);
    MFBytes(request,1,query);return request;
}
static BOOL MFHeader(MFField message,NSUInteger *budget,NSMutableDictionary *out) {
    MFReader r={message.bytes,message.length,0,budget,NO};MFField f;uint64_t seen=0;
    while(MFNext(&r,&f)){
        if(f.number==1||f.number==2||f.number==4){
            if(!MFKnown(f,0,&seen)||f.integer>1)return NO;
            if(f.number==1)out[@"cacheValid"]=@(f.integer!=0);
            if(f.number==4)out[@"isEmpty"]=@(f.integer!=0);
        }else if(f.number==3){
            if(!MFKnown(f,0,&seen)||(f.integer>UINT32_MAX&&f.integer<UINT64_C(0xffffffff80000000)))return NO;
            uint32_t low=(uint32_t)f.integer;int32_t value;memcpy(&value,&low,4);out[@"statusCode"]=@(value);
        }else if(f.number==5||f.number==6){if(!MFKnown(f,0,&seen))return NO;}
        else if(f.number==7){if(!MFKnown(f,2,&seen)||!MFString(f,4096))return NO;}
    }
    return !r.bad;
}
static BOOL MFMixability(const uint8_t *bytes,NSUInteger length,NSUInteger *budget,NSMutableDictionary *out) {
    MFReader r={bytes,length,0,budget,NO};MFField f;uint64_t seen=0;BOOL mixable=NO;
    while(MFNext(&r,&f)){
        if(f.number==1){if(!MFKnown(f,0,&seen)||f.integer>1)return NO;mixable=f.integer!=0;}
        else if(f.number==2){if(!MFKnown(f,1,&seen))return NO;}
    }
    if(r.bad)return NO;
    // A genuine typed proto3 message defaults mixable to false, including an empty body.
    out[@"typedMixable"]=@(mixable);return YES;
}
static BOOL MFAny(MFField message,NSUInteger *budget,NSMutableDictionary *out,BOOL decode) {
    MFReader r={message.bytes,message.length,0,budget,NO};MFField f;uint64_t seen=0;
    NSString *url=nil;NSUInteger payload=0;const uint8_t *payloadBytes=NULL;
    while(MFNext(&r,&f)){
        if(f.number==1){if(!MFKnown(f,2,&seen)||(url=MFString(f,512))==nil)return NO;}
        else if(f.number==2){if(!MFKnown(f,2,&seen))return NO;payload=f.length;payloadBytes=f.bytes;}
    }
    if(r.bad||(url&&[url rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location!=NSNotFound)||
        (url&&[url rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location!=NSNotFound))return NO;
    out[@"typeURL"]=url?:NSNull.null;out[@"payloadBytes"]=@(payload);
    // Any permits arbitrary URL prefixes; its final component is the canonical
    // protobuf identity. Only readiness decodes the typed message; inspection stays envelope-only.
    NSRange slash=[url rangeOfString:@"/" options:NSBackwardsSearch];
    BOOL type=url.length&&slash.location!=NSNotFound&&slash.location>0&&
        [[url substringFromIndex:slash.location+1]isEqual:@"spotify.playlistmixing.extensions.mixability.Mixability"];
    out[@"typeVerified"]=@(type);return !decode||!type||MFMixability(payloadBytes,payload,budget,out);
}
static BOOL MFEntity(MFField message,NSUInteger *budget,NSArray *uris,NSMutableSet *entities,NSMutableArray *rows,BOOL decode) {
    MFReader r={message.bytes,message.length,0,budget,NO};MFField f;uint64_t seen=0;NSString *uri=nil;
    NSMutableDictionary *row=[@{@"extensionKind":@219,@"headerPresent":@NO,@"cacheValid":NSNull.null,
        @"statusCode":NSNull.null,@"isEmpty":NSNull.null,@"typeURL":NSNull.null,
        @"typeVerified":@NO,@"payloadBytes":@0}mutableCopy];
    while(MFNext(&r,&f)){
        if(f.number==1){if(!MFKnown(f,2,&seen)||(uri=MFString(f,36))==nil)return NO;}
        else if(f.number==2){if(!MFKnown(f,2,&seen)||!MFHeader(f,budget,row))return NO;row[@"headerPresent"]=@YES;}
        else if(f.number==3){if(!MFKnown(f,2,&seen)||!MFAny(f,budget,row,decode))return NO;}
    }
    if(r.bad||![uris containsObject:uri]||[entities containsObject:uri]||rows.count>=2)return NO;
    [entities addObject:uri];row[@"requestedURIIndex"]=@([uris indexOfObject:uri]);
    [rows addObject:row];return YES;
}
static BOOL MFExtension(MFField message,NSUInteger *budget,NSArray *uris,NSMutableSet *entities,NSMutableArray *rows,BOOL decode) {
    MFReader r={message.bytes,message.length,0,budget,NO};MFField f;uint64_t seen=0;uint64_t kind=0;
    while(MFNext(&r,&f)){
        if(f.number==1){if(!MFKnown(f,0,&seen))return NO;kind=f.integer;}
        else if(f.number==2){if(f.wire!=2||!MFEntity(f,budget,uris,entities,rows,decode))return NO;}
    }
    return !r.bad&&kind==219;
}
static NSDictionary *MFInspect(NSData *response,NSArray<NSString *> *uris,NSString **error,BOOL decode) {
    if(error)*error=nil;NSArray *requested=MFURIs(uris);
    if(!requested||![response isKindOfClass:NSData.class]||response.length>64*1024){
        MFError(error,@"Invalid Mixability Fetch input or response larger than 64 KiB");return nil;}
    NSUInteger budget=4096;MFReader r={response.bytes,response.length,0,&budget,NO};MFField f;
    NSMutableArray *rows=[NSMutableArray array];NSMutableSet *entities=[NSMutableSet set];
    while(MFNext(&r,&f))if(f.number==1&&(f.wire!=2||!MFExtension(f,&budget,requested,entities,rows,decode))){r.bad=YES;break;}
    if(r.bad){MFError(error,@"Malformed or unexpected Mixability Fetch envelope");return nil;}
    return @{@"metadataDecoded":@NO,@"requestedCount":@(requested.count),@"returnedCount":@(rows.count),
             @"allRequestedReturned":@(rows.count==requested.count),@"entries":rows};
}

NSDictionary *SGAutoDJMixabilityFetchInspect(NSData *response,NSArray<NSString *> *uris,NSString **error) {
    return MFInspect(response,uris,error,NO);
}
SGAutoDJMixabilityReadiness SGAutoDJMixabilityFetchReadiness(NSData *response,NSArray<NSString *> *uris,NSString **error) {
    if(error)*error=nil;
    NSArray *requested=MFURIs(uris);
    if(!requested){MFError(error,@"Mixability readiness requires one or two Spotify track URIs");return SGAutoDJMixabilityMalformed;}
    NSDictionary *summary=MFInspect(response,uris,error,YES);if(!summary)return SGAutoDJMixabilityMalformed;
    NSUInteger ready=0;BOOL unavailable=NO;
    for(NSDictionary *row in summary[@"entries"]){
        BOOL resolved=[row[@"headerPresent"]boolValue]&&[row[@"cacheValid"]isEqual:@YES]&&
            [row[@"statusCode"]isEqual:@200]&&![row[@"isEmpty"]isEqual:@YES]&&
            [row[@"typeVerified"]boolValue]&&row[@"typedMixable"]!=nil;
        if(!resolved)continue;
        if([row[@"typedMixable"]boolValue])++ready;else unavailable=YES;
    }
    if(unavailable)return SGAutoDJMixabilityUnavailable;
    return ready==requested.count?SGAutoDJMixabilityReady:SGAutoDJMixabilityUnknown;
}
