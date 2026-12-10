#import "SGAutoDJTrackDuration.h"
#include <stdint.h>
#include <string.h>
typedef struct{const uint8_t*b;NSUInteger n,p,*budget;BOOL bad;} TDReader;
typedef struct{uint32_t number;unsigned wire;uint64_t integer;const uint8_t*b;NSUInteger n;} TDField;
static BOOL Varint(TDReader*r,uint64_t*v){*v=0;for(unsigned i=0;i<10;++i){if(r->p==r->n){r->bad=YES;return NO;}uint8_t b=r->b[r->p++];if(i==9&&b>1){r->bad=YES;return NO;}*v|=(uint64_t)(b&127)<<(7*i);if(!(b&128))return YES;}r->bad=YES;return NO;}
static BOOL Next(TDReader*r,TDField*f){if(r->bad||r->p==r->n)return NO;uint64_t key,n=0;if(!*r->budget||!Varint(r,&key)||!(key>>3)||(key>>3)>0x1fffffff){r->bad=YES;return NO;}--*r->budget;*f=(TDField){.number=(uint32_t)(key>>3),.wire=(unsigned)(key&7)};switch(f->wire){case 0:return Varint(r,&f->integer);case 1:n=8;break;case 5:n=4;break;case 2:if(!Varint(r,&n))return NO;break;default:r->bad=YES;return NO;}if(n>r->n-r->p){r->bad=YES;return NO;}f->b=r->b+r->p;f->n=(NSUInteger)n;r->p+=f->n;return YES;}
static BOOL Once(TDField f,unsigned wire,uint64_t*seen){uint64_t bit=UINT64_C(1)<<f.number;if(f.wire!=wire||(*seen&bit))return NO;*seen|=bit;return YES;}
static NSString*Text(TDField f,NSUInteger cap){if(f.wire!=2||!f.n||f.n>cap||memchr(f.b,0,f.n))return nil;return [[NSString alloc]initWithBytes:f.b length:f.n encoding:NSUTF8StringEncoding];}
static NSData*GID(id uri){if(![uri isKindOfClass:NSString.class]||[uri length]!=36||![uri hasPrefix:@"spotify:track:"])return nil;const char*alphabet="0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ";unsigned __int128 value=0,maximum=~(unsigned __int128)0;for(NSUInteger i=14;i<36;++i){unichar c=[uri characterAtIndex:i];if(c>127)return nil;const char*p=c?strchr(alphabet,(char)c):NULL;if(!p)return nil;unsigned digit=(unsigned)(p-alphabet);if(value>(maximum-digit)/62)return nil;value=value*62+digit;}uint8_t bytes[16];for(int i=15;i>=0;--i){bytes[i]=(uint8_t)value;value>>=8;}return [NSData dataWithBytes:bytes length:16];}
static BOOL Header(TDField message,NSUInteger*budget){TDReader r={message.b,message.n,0,budget,NO};TDField f;uint64_t seen=0;BOOL valid=NO,empty=NO;int32_t status=0;while(Next(&r,&f)){if(f.number==1||f.number==2||f.number==4){if(!Once(f,0,&seen)||f.integer>1)return NO;if(f.number==1)valid=f.integer!=0;if(f.number==4)empty=f.integer!=0;}else if(f.number==3){if(!Once(f,0,&seen)||(f.integer>UINT32_MAX&&f.integer<UINT64_C(0xffffffff80000000)))return NO;uint32_t low=(uint32_t)f.integer;memcpy(&status,&low,4);}else if(f.number==5||f.number==6){if(!Once(f,0,&seen))return NO;}else if(f.number==7){if(!Once(f,2,&seen)||f.n>4096||(f.n&&(![[NSString alloc]initWithBytes:f.b length:f.n encoding:NSUTF8StringEncoding]||memchr(f.b,0,f.n))))return NO;}}return !r.bad&&valid&&status==200&&!empty;}
// Descriptor-proven Track top-level fields: validate known wire types and
// singular uniqueness even when their unrelated nested contents stay opaque.
static BOOL TrackField(TDField f,uint64_t*seen){unsigned wire;BOOL repeated=NO,text=NO;
 switch(f.number){
 case 5:case 6:case 7:case 8:case 9:case 17:case 18:wire=0;break;
 case 1:wire=2;break;
 case 2:case 27:case 28:case 36:wire=2;text=YES;break;
 case 16:case 22:wire=2;text=YES;repeated=YES;break;
 case 3:case 21:case 24:case 51:wire=2;break;
 case 4:case 10:case 11:case 12:case 13:case 14:case 15:case 19:case 25:case 32:case 38:case 41:wire=2;repeated=YES;break;
 default:return YES;
 }
 if(f.wire!=wire||(!repeated&&!Once(f,wire,seen)))return NO;
 if((f.number==9||f.number==18)&&f.integer>1)return NO;
 if(text&&(f.n>65536||(f.n&&memchr(f.b,0,f.n))||![[NSString alloc]initWithBytes:f.b length:f.n encoding:NSUTF8StringEncoding]))return NO;
 return YES;
}
// Alternatives are separate nested Track records. Read the duration only
// from the outer record, whose GID must still match the requested entity.
static NSNumber*Track(TDField message,NSString*uri,NSUInteger*budget){TDReader r={message.b,message.n,0,budget,NO};TDField f;uint64_t seen=0;NSData*gid=nil;NSString*canonical=nil;int32_t duration=0;uint64_t allSeen=0;while(Next(&r,&f)){if(!TrackField(f,&allSeen))return nil;if(f.number==1){if(!Once(f,2,&seen)||f.n!=16)return nil;gid=[NSData dataWithBytes:f.b length:f.n];}else if(f.number==7){if(!Once(f,0,&seen)||f.integer>UINT32_MAX)return nil;uint32_t u=(uint32_t)f.integer;int64_t signedValue=(u&1)?-(int64_t)(u>>1)-1:(int64_t)(u>>1);duration=(int32_t)signedValue;}else if(f.number==36){if(!Once(f,2,&seen)||(canonical=Text(f,36))==nil)return nil;}}if(r.bad||!(seen&(UINT64_C(1)<<7))||duration<=0||duration>24*60*60*1000||!GID(canonical)||![gid isEqual:GID(uri)])return nil;return @(duration);}
static NSNumber*Any(TDField message,NSString*uri,NSUInteger*budget){TDReader r={message.b,message.n,0,budget,NO};TDField f,payload={0,0,0,NULL,0};uint64_t seen=0;NSString*type=nil;while(Next(&r,&f)){if(f.number==1){if(!Once(f,2,&seen)||(type=Text(f,256))==nil)return nil;}else if(f.number==2){if(!Once(f,2,&seen))return nil;payload=f;}}if(r.bad||!(seen&(UINT64_C(1)<<2))||![type isEqual:@"type.googleapis.com/spotify.metadata.Track"])return nil;return Track(payload,uri,budget);}
static BOOL Entity(TDField message,NSSet*requested,NSMutableDictionary*values,NSUInteger*budget){TDReader r={message.b,message.n,0,budget,NO};TDField f,header={0,0,0,NULL,0},any={0,0,0,NULL,0};uint64_t seen=0;NSString*uri=nil;while(Next(&r,&f)){if(f.number==1){if(!Once(f,2,&seen)||(uri=Text(f,36))==nil)return NO;}else if(f.number==2){if(!Once(f,2,&seen))return NO;header=f;}else if(f.number==3){if(!Once(f,2,&seen))return NO;any=f;}}if(r.bad||![requested containsObject:uri]||values[uri]||!(seen&(UINT64_C(1)<<2))||!(seen&(UINT64_C(1)<<3))||!Header(header,budget))return NO;NSNumber*value=Any(any,uri,budget);if(!value)return NO;values[uri]=value;return YES;}
static BOOL Group(TDField message,NSSet*requested,NSMutableDictionary*values,NSUInteger*budget){TDReader r={message.b,message.n,0,budget,NO};TDField f;uint64_t seen=0;BOOL kind=NO;NSMutableArray*entities=NSMutableArray.array;while(Next(&r,&f)){if(f.number==1){if(!Once(f,0,&seen)||f.integer!=10)return NO;kind=YES;}else if(f.number==2){if(f.wire!=2||entities.count>=requested.count)return NO;[entities addObject:[NSValue valueWithBytes:&f objCType:@encode(TDField)]];}}if(r.bad||!kind||!entities.count)return NO;NSMutableDictionary*groupValues=NSMutableDictionary.dictionary;for(NSValue*box in entities){TDField entity;[box getValue:&entity];if(!Entity(entity,requested,groupValues,budget))return NO;}for(NSString*uri in groupValues){if(values[uri])return NO;values[uri]=groupValues[uri];}return YES;}
NSDictionary<NSString*,NSNumber*>*SGAutoDJTrackDurationDecode(NSData*response,NSArray<NSString*>*uris,NSString**error){if(error)*error=nil;if(![response isKindOfClass:NSData.class]||!response.length||response.length>4*1024*1024||![uris isKindOfClass:NSArray.class]||!uris.count||uris.count>2)goto fail;for(id uri in uris)if(!GID(uri))goto fail;{NSSet*requested=[NSSet setWithArray:uris];if(requested.count!=uris.count)goto fail;NSMutableDictionary*values=NSMutableDictionary.dictionary;NSUInteger budget=200000,count=0;TDReader r={(const uint8_t*)response.bytes,response.length,0,&budget,NO};TDField f;while(Next(&r,&f)){if(f.number==1){if(f.wire!=2||++count>requested.count||!Group(f,requested,values,&budget))goto fail;}}if(r.bad||!count||values.count!=requested.count||![[NSSet setWithArray:values.allKeys]isEqualToSet:requested])goto fail;return [values copy];}fail:if(error)*error=@"Unresolved, malformed, ambiguous or over-budget typed TRACK_V4 duration response";return nil;}


static void TDWriteVarint(NSMutableData *data,uint64_t value){do{uint8_t byte=value&127;value>>=7;if(value)byte|=128;[data appendBytes:&byte length:1];}while(value);}
static void TDWriteBytes(NSMutableData *data,unsigned field,NSData *value){TDWriteVarint(data,(uint64_t)field*8+2);TDWriteVarint(data,value.length);[data appendData:value];}
NSData *SGAutoDJTrackDurationRequest(NSArray<NSString *> *uris){
 if(![uris isKindOfClass:NSArray.class]||uris.count!=2)return nil;
 for(id uri in uris)if(!GID(uri))return nil;
 NSMutableData *query=[NSMutableData data],*request=[NSMutableData data];
 TDWriteVarint(query,8);TDWriteVarint(query,10);
 for(NSString *uri in [NSOrderedSet orderedSetWithArray:uris])TDWriteBytes(query,2,[uri dataUsingEncoding:NSUTF8StringEncoding]);
 TDWriteBytes(request,1,query);return [request copy];
}
