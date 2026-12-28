#pragma once
#import <Foundation/Foundation.h>
#include <math.h>

// Automatic can promote one of Spotify's own recommendations BEHIND the
// already cued pair. No search, history, playback or skip is involved.
#define SGDJClubOrderOff @"spotifyglass.autodj.keepAutoplayOrder"

static inline BOOL SGDJClubOrderEnabled(void) {
    return ![NSUserDefaults.standardUserDefaults boolForKey:SGDJClubOrderOff];
}

// A station can repeat an artist under artist_uri:1 (guest) or :2. Use
// artist identities, never similar titles, inferred nationalities or names.
static inline BOOL SGDJClubSharedArtist(NSDictionary *a, NSDictionary *b) {
    for (NSString *k in @[@"artist_uri",@"artist_uri:1",@"artist_uri:2"]) {
        NSString *artist=a[k];
        if (![artist isKindOfClass:NSString.class] || ![artist hasPrefix:@"spotify:artist:"] || artist.length!=37) continue;
        if ([artist isEqual:b[@"artist_uri"]] || [artist isEqual:b[@"artist_uri:1"]] ||
            [artist isEqual:b[@"artist_uri:2"]]) return YES;
    }
    return NO;
}

enum {
    SGDJClubGenre = 1u, SGDJClubKey = 2u, SGDJClubLevel = 4u, SGDJClubPace = 8u,
    SGDJClubRhythm = 16u, SGDJClubDelivery = 32u
};
typedef struct { double cost, drift; BOOL mismatch; unsigned evidence, conflicts; } SGDJClubEdge;
static inline NSString *SGDJClubGenreName(id raw) {
    if (![raw isKindOfClass:NSString.class]) return nil;
    NSString *name=[raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!name.length || [name caseInsensitiveCompare:@"unknown"]==NSOrderedSame ||
        [name caseInsensitiveCompare:@"n/a"]==NSOrderedSame) return nil;
    return name;
}
static inline SGDJClubEdge SGDJClubDistance(NSDictionary *a, NSDictionary *b,
                                             NSDictionary *end, NSDictionary *intro) {
    double d=fabs(log2([end[@"bpm"] doubleValue]/[intro[@"bpm"] doubleValue]));
    // Half-time can lock but a change of perceived speed is not a tie.
    BOOL folded=fabs(d-1.)<d;
    double drift=exp2(folded ? fabs(d-1.) : d)-1.;
    double cost=fmin(drift,.21)*100.+(folded ? 4. : 0.);
    unsigned evidence=0, conflicts=0;
    NSString *genreA=SGDJClubGenreName(a[@"genre"]), *genreB=SGDJClubGenreName(b[@"genre"]);
    if (genreA && genreB) {
        evidence|=SGDJClubGenre;
        if ([genreA caseInsensitiveCompare:genreB]!=NSOrderedSame) {
            conflicts|=SGDJClubGenre;
            cost+=14.;
        } else cost-=1.;
    }
    if (SGDJClubSharedArtist(a,b)) cost-=2.;
    if ([b[@"collection.in_collection"] isEqual:@"true"]) cost-=.5;
    NSNumber *keyA=end[@"keyOut"], *keyB=intro[@"keyIn"];
    if (keyA && keyB) {
        evidence|=SGDJClubKey;
        int distance=abs(keyA.intValue-keyB.intValue);
        distance=MIN(distance,12-distance);
        if (distance && end[@"minorOut"] && intro[@"minorIn"] &&
            [end[@"minorOut"] boolValue]!=[intro[@"minorIn"] boolValue]) distance++;
        cost+=fmin(6.,fmax(0.,distance-1.)*1.8);
        if (distance>=5) conflicts|=SGDJClubKey;
    }
    if (end[@"levelOut"] && intro[@"levelIn"]) {
        evidence|=SGDJClubLevel;
        double step=fabs([end[@"levelOut"] doubleValue]-[intro[@"levelIn"] doubleValue]);
        cost+=fmin(9.,fmax(0.,step-3.)*1.25);
        if (step>9.) conflicts|=SGDJClubLevel;
    }
    if (end[@"paceOut"] && intro[@"paceIn"]) {
        evidence|=SGDJClubPace;
        double shift=fabs(log2([end[@"paceOut"] doubleValue]/[intro[@"paceIn"] doubleValue]));
        cost+=fmin(8.,shift*7.);
        if (shift>.84) conflicts|=SGDJClubPace;
    }
    // Equal BPM is a poor match if both kick and bass vanish. Give a
    // controlled lift more room than an abrupt loss of the dance pulse.
    if (end[@"rhythmOut"] && intro[@"rhythmIn"]) {
        evidence|=SGDJClubRhythm;
        double step=[intro[@"rhythmIn"] doubleValue]-[end[@"rhythmOut"] doubleValue];
        cost+=fmax(0.,fabs(step)-.19)*(step<0. ? 14. : 10.);
        if (step<-.57 || step>.75) conflicts|=SGDJClubRhythm;
    }
    if (end[@"deliveryOut"] && intro[@"deliveryIn"]) {
        evidence|=SGDJClubDelivery;
        double change=fabs([intro[@"deliveryIn"] doubleValue]-[end[@"deliveryOut"] doubleValue]);
        // Delivery alone only breaks close ties, except at the extremes.
        cost+=fmax(0.,change-.24)*9.;
        if (change>.73) conflicts|=SGDJClubDelivery;
    }
    return (SGDJClubEdge){cost,drift,conflicts!=0,evidence,conflicts};
}

// Each kind of clash counts separately. A key change cannot pay for
// pushing the same genre jump one track later, even on a better total.
static inline BOOL SGDJClubWorseExits(SGDJClubEdge oldA, SGDJClubEdge oldB,
                                     SGDJClubEdge newA, SGDJClubEdge newB) {
    unsigned lost=(oldA.evidence & ~newA.evidence) | (oldB.evidence & ~newB.evidence);
    unsigned added=(newA.conflicts | newB.conflicts) & ~(oldA.conflicts | oldB.conflicts);
    unsigned doubled=(newA.conflicts & newB.conflicts) & ~(oldA.conflicts & oldB.conflicts);
    return lost || added || doubled ||
        (newA.mismatch+newB.mismatch > oldA.mismatch+oldB.mismatch);
}

// rows[0] is already the incoming track. Only compare complete, URI-bound
// native source measurements. A weak or marginal win keeps the original order.
// Price the following joins too, so solving one clash cannot create two.
static inline NSUInteger SGDJClubPromotion(NSArray *rows, NSArray *profiles) {
    NSUInteger count=profiles.count;
    if (count<3 || count>5 || rows.count<count) return NSNotFound;
    SGDJClubEdge link[5][5]={0};
    for (NSUInteger i=0; i<count; i++) {
        NSDictionary *p=profiles[i];
        if (![p isKindOfClass:NSDictionary.class] || ![p[@"uri"] isEqual:rows[i][@"uri"]] ||
            ![p[@"bpm"] isKindOfClass:NSNumber.class] ||
            !([p[@"bpm"] doubleValue]>=40. && [p[@"bpm"] doubleValue]<=240.)) return NSNotFound;
    }
    for (NSUInteger i=0; i<count; i++) for (NSUInteger j=0; j<count; j++) if (i!=j)
        link[i][j]=SGDJClubDistance(rows[i][@"metadata"],rows[j][@"metadata"],profiles[i],profiles[j]);
    SGDJClubEdge first=link[0][1];
    if (!first.mismatch && first.drift<=.045 && first.cost<8.) return NSNotFound;
    NSUInteger best=NSNotFound;
    double advantage=4.;
    for (NSUInteger j=2; j<MIN(count,4u); j++) {
        // A final row can supply an untouched successor without being a
        // candidate. Never move a song if its displaced exit is unknown.
        if (j+1==count && rows.count>count) break;
        SGDJClubEdge proposed=link[0][j];
        // An unknown genre, key or level must not appear to resolve a
        // measured clash. Compare like for like before moving any row.
        if (first.evidence & ~proposed.evidence) continue;
        if (proposed.mismatch || proposed.drift>.042 || proposed.cost>7. ||
            first.cost-proposed.cost<4.) continue;
        // [0,1,...,j,j+1] -> [0,j,1,...,j-1,j+1]. The middle is unchanged.
        // Each removed join needs comparable evidence at its replacement.
        // Summing flags across the window could hide a missing outgoing
        // level behind another song's well-measured entrance.
        SGDJClubEdge oldExit=j+1<count ? link[j][j+1] : (SGDJClubEdge){0};
        SGDJClubEdge newExit=j+1<count ? link[j-1][j+1] : (SGDJClubEdge){0};
        if (SGDJClubWorseExits(link[j-1][j],oldExit,link[j][1],newExit)) continue;
        double before=link[j-1][j].cost+oldExit.cost, after=link[j][1].cost+newExit.cost;
        double gain=first.cost-proposed.cost;
        if (gain+before-after<2.) continue;
        gain+=.45*(before-after)-.65*(j-2);
        if (gain>advantage) { best=j; advantage=gain; }
    }
    return best;
}
