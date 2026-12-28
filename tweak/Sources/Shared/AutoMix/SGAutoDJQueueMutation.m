#import "SGAutoDJOrderedQueue.h"
#import "../../Core/SGAutoDJContextPolicy.h"
#include <stdint.h>
#include <math.h>
#include <string.h>

typedef struct {
  const uint8_t *p;
  NSUInteger n, at;
  BOOL bad;
} QMReader;
typedef struct {
  uint32_t field;
  unsigned wire;
  uint64_t integer;
  const uint8_t *p;
  NSUInteger n;
} QMField;
static BOOL QMVarint(QMReader *r, uint64_t *v) {
  *v = 0;
  for (unsigned i = 0; i < 10; i++) {
    if (r->at >= r->n) {
      r->bad = YES;
      return NO;
    }
    uint8_t b = r->p[r->at++];
    if (i == 9 && b > 1) {
      r->bad = YES;
      return NO;
    }
    *v |= (uint64_t)(b & 127) << (i * 7);
    if (!(b & 128))
      return YES;
  }
  r->bad = YES;
  return NO;
}
static BOOL QMNext(QMReader *r, QMField *f) {
  if (r->bad || r->at == r->n)
    return NO;
  uint64_t k, z = 0;
  if (!QMVarint(r, &k) || !(k >> 3) || (k >> 3) > 0x1fffffff) {
    r->bad = YES;
    return NO;
  }
  *f = (QMField){(uint32_t)(k >> 3), (unsigned)(k & 7), 0, NULL, 0};
  switch (f->wire) {
  case 0:
    if (!QMVarint(r, &f->integer))
      return NO;
    return YES;
  case 1:
    z = 8;
    break;
  case 2:
    if (!QMVarint(r, &z))
      return NO;
    break;
  case 5:
    z = 4;
    break;
  default:
    r->bad = YES;
    return NO;
  }
  if (z > r->n - r->at) {
    r->bad = YES;
    return NO;
  }
  f->p = r->p + r->at;
  f->n = (NSUInteger)z;
  r->at += f->n;
  return YES;
}
static void QMW(NSMutableData *d, uint64_t v) {
  while (v >= 128) {
    uint8_t b = (v & 127) | 128;
    [d appendBytes:&b length:1];
    v >>= 7;
  }
  uint8_t b = (uint8_t)v;
  [d appendBytes:&b length:1];
}
static void QMB(NSMutableData *d, unsigned field, NSData *b) {
  QMW(d, ((uint64_t)field << 3) | 2);
  QMW(d, b.length);
  [d appendData:b];
}
static NSString *QMS(QMField f) {
  if (f.wire != 2 || f.n > 65536 || (f.n && memchr(f.p, 0, f.n)))
    return nil;
  return [[NSString alloc] initWithBytes:f.p
                                  length:f.n
                                encoding:NSUTF8StringEncoding];
}
static BOOL QMMap(NSData *wire, NSMutableDictionary *map, NSString **keyOut) {
  QMReader r = {wire.bytes, wire.length, 0, NO};
  QMField f;
  NSString *k = nil, *v = nil;
  unsigned seen = 0;
  while (QMNext(&r, &f)) {
    if (f.field == 1) {
      if (f.wire != 2 || (seen & 1) || (k = QMS(f)) == nil)
        return NO;
      seen |= 1;
    } else if (f.field == 2) {
      if (f.wire != 2 || (seen & 2) || (v = QMS(f)) == nil)
        return NO;
      seen |= 2;
    }
  }
  if (r.bad || seen != 3 || !k || !v)
    return NO;
  if (map) {
    if (map[k])
      return NO;
    map[k] = v;
  }
  if (keyOut)
    *keyOut = k;
  return YES;
}
static BOOL QMTop(NSData *wire, NSMutableArray **next,
                  NSMutableArray **previous, uint64_t *revision) {
  QMReader r = {wire.bytes, wire.length, 0, NO};
  QMField f;
  NSMutableArray *n = [NSMutableArray new], *p = [NSMutableArray new];
  BOOL rev = NO;
  while (QMNext(&r, &f)) {
    if (f.field == 1) {
      if (f.wire != 0 || rev)
        return NO;
      rev = YES;
      if (revision)
        *revision = f.integer;
    } else if (f.field == 3 || f.field == 4) {
      if (f.wire != 2)
        return NO;
      [(f.field == 3 ? n : p) addObject:[NSData dataWithBytes:f.p length:f.n]];
    }
  }
  if (r.bad || !rev)
    return NO;
  if (next)
    *next = n;
  if (previous)
    *previous = p;
  return YES;
}
static NSData *QMCur(NSData *wire) {
  QMReader r = {wire.bytes, wire.length, 0, NO};
  QMField f;
  NSData *current = nil;
  while (QMNext(&r, &f)) {
    if (f.field == 2) {
      if (f.wire != 2 || current)
        return nil;
      current = [NSData dataWithBytes:f.p length:f.n];
    }
  }
  return r.bad ? nil : current;
}
static NSData *QMTrackEdit(NSData *track, NSDictionary *before,
                           NSDictionary *after) {
  QMReader r = {track.bytes, track.length, 0, NO};
  QMField f;
  NSMutableData *out = [NSMutableData new];
  NSMutableDictionary *seen = [NSMutableDictionary new];
  BOOL uri = NO;
  while (r.at < r.n) {
    NSUInteger start = r.at;
    if (!QMNext(&r, &f))
      return nil;
    if (f.field == 1) {
      if (uri || f.wire != 2)
        return nil;
      uri = YES;
      [out appendBytes:r.p + start length:r.at - start];
    } else if (f.field == 3) {
      if (f.wire != 2)
        return nil;
      NSString *key = nil;
      if (!QMMap([NSData dataWithBytes:f.p length:f.n], seen, &key))
        return nil;
      id old = before[key];
      id value = after[key];
      if ((old == value) || [old isEqual:value]) {
        [out appendBytes:r.p + start length:r.at - start];
        continue;
      }
      if (value) {
        NSMutableData *entry = [NSMutableData new];
        QMReader er = {f.p, f.n, 0, NO};
        QMField ef;
        while (er.at < er.n) {
          NSUInteger es = er.at;
          if (!QMNext(&er, &ef))
            return nil;
          if (ef.field == 2)
            QMB(entry, 2, [value dataUsingEncoding:NSUTF8StringEncoding]);
          else
            [entry appendBytes:er.p + es length:er.at - es];
        }
        if (er.bad)
          return nil;
        QMB(out, 3, entry);
      }
    } else
      [out appendBytes:r.p + start length:r.at - start];
  }
  if (r.bad || !uri)
    return nil;
  for (NSString *key in
       [[after allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
    if (!before[key]) {
      NSMutableData *entry = [NSMutableData new];
      QMB(entry, 1, [key dataUsingEncoding:NSUTF8StringEncoding]);
      QMB(entry, 2, [after[key] dataUsingEncoding:NSUTF8StringEncoding]);
      QMB(out, 3, entry);
    }
  }
  return out;
}
static NSData *QMProvidedEdit(NSData *provided, NSDictionary *before,
                              NSDictionary *after) {
  QMReader r = {provided.bytes, provided.length, 0, NO};
  QMField f;
  NSMutableData *out = [NSMutableData new];
  BOOL track = NO;
  while (r.at < r.n) {
    NSUInteger start = r.at;
    if (!QMNext(&r, &f))
      return nil;
    if (f.field == 1) {
      if (track || f.wire != 2)
        return nil;
      track = YES;
      NSData *t =
          QMTrackEdit([NSData dataWithBytes:f.p length:f.n], before, after);
      if (!t)
        return nil;
      QMB(out, 1, t);
    } else
      [out appendBytes:r.p + start length:r.at - start];
  }
  return !r.bad && track ? out : nil;
}
static BOOL QMMapSafe(NSDictionary *m) {
  if (![m isKindOfClass:NSDictionary.class] || m.count > 4096)
    return NO;
  for (id k in m) {
    id v = m[k];
    if (![k isKindOfClass:NSString.class] || ![k length] || [k length] > 1024 ||
        ![v isKindOfClass:NSString.class] || [v length] > 65536)
      return NO;
    NSData *kd = [k dataUsingEncoding:NSUTF8StringEncoding
                 allowLossyConversion:NO],
           *vd = [v dataUsingEncoding:NSUTF8StringEncoding
                 allowLossyConversion:NO];
    if (!kd || !vd || kd.length > 1024 || vd.length > 65536 ||
        memchr(kd.bytes, 0, kd.length) || memchr(vd.bytes, 0, vd.length))
      return NO;
  }
  return YES;
}
static BOOL QMRevision(NSString *s, uint64_t *v) {
  if (![s isKindOfClass:NSString.class] || !s.length || s.length > 20)
    return NO;
  uint64_t x = 0;
  for (NSUInteger i = 0; i < s.length; i++) {
    unichar c = [s characterAtIndex:i];
    if (c < '0' || c > '9' || x > (UINT64_MAX - (c - '0')) / 10)
      return NO;
    x = x * 10 + c - '0';
  }
  if (v)
    *v = x;
  return YES;
}
static NSData *QMEnvelope(NSArray *next, NSArray *previous, uint64_t revision,
                          NSData *template) {
  NSMutableData *out = [NSMutableData new];
  if (!template) {
    QMW(out, 24);
    QMW(out, revision);
    for (NSData *x in next)
      QMB(out, 1, x);
    for (NSData *x in previous)
      QMB(out, 2, x);
    return out;
  }
  QMReader r = {template.bytes, template.length, 0, NO};
  QMField f;
  BOOL rev = NO, ninsert = NO, pinsert = NO;
  while (r.at < r.n) {
    NSUInteger start = r.at;
    if (!QMNext(&r, &f))
      return nil;
    if (f.field == 1 || f.field == 2) {
      if (f.wire != 2)
        return nil;
      BOOL *done = f.field == 1 ? &ninsert : &pinsert;
      if (!*done) {
        for (NSData *x in (f.field == 1 ? next : previous))
          QMB(out, f.field, x);
        *done = YES;
      }
    } else if (f.field == 3) {
      if (f.wire != 0 || rev)
        return nil;
      rev = YES;
      if (!ninsert) {
        for (NSData *x in next)
          QMB(out, 1, x);
        ninsert = YES;
      }
      if (!pinsert) {
        for (NSData *x in previous)
          QMB(out, 2, x);
        pinsert = YES;
      }
      QMW(out, 24);
      QMW(out, revision);
    } else
      [out appendBytes:r.p + start length:r.at - start];
  }
  if (r.bad || !rev)
    return nil;
  if (!ninsert)
    for (NSData *x in next)
      QMB(out, 1, x);
  if (!pinsert)
    for (NSData *x in previous)
      QMB(out, 2, x);
  return out;
}
static NSDictionary *QMDecoded(NSData *wire, NSString *uri, NSString *uid) {
  return SGAutoDJOrderedQueueDecode(wire, uri, uid, NULL);
}
static BOOL QMRowMutationSafe(NSDictionary *row) {
  id hidden = row[@"metadata"][@"hidden"];
  return [row[@"kind"] isEqual:@"track"] &&
         [@[ @"queue", @"context", @"autoplay" ]
             containsObject:row[@"provider"]] &&
         [row[@"removed"] isKindOfClass:NSArray.class] &&
         [row[@"removed"] count] == 0 &&
         [row[@"blocked"] isKindOfClass:NSArray.class] &&
         [row[@"blocked"] count] == 0 &&
         (!hidden || [hidden isEqual:@"false"]) &&
         [row[@"metadata"] isKindOfClass:NSDictionary.class];
}
static BOOL QMTarget(NSDictionary *q, NSDictionary *t,
                     SGAutoDJQueueMutationPurpose purpose, NSArray **rowsOut,
                     NSUInteger *indexOut, NSDictionary **rowOut) {
  NSString *role = t[@"role"], *uri = t[@"uri"], *uid = t[@"uid"];
  id idx = t[@"rawIndex"];
  if (!([role isEqual:@"next"] || [role isEqual:@"previous"]) ||
      ![uri isKindOfClass:NSString.class] ||
      ![uid isKindOfClass:NSString.class] ||
      ![idx isKindOfClass:NSNumber.class] ||
      CFGetTypeID((__bridge CFTypeRef)idx) == CFBooleanGetTypeID())
    return NO;
  NSArray *next = q[@"nextTracks"], *prev = q[@"previousTracks"];
  NSUInteger hits = 0;
  NSDictionary *hit = nil;
  NSString *hitRole = nil;
  for (NSDictionary *x in next) {
    if ([x[@"uri"] isEqual:uri] && [x[@"uid"] isEqual:uid]) {
      hits++;
      hit = x;
      hitRole = @"next";
    }
  }
  for (NSDictionary *x in prev) {
    if ([x[@"uri"] isEqual:uri] && [x[@"uid"] isEqual:uid]) {
      hits++;
      hit = x;
      hitRole = @"previous";
    }
  }
  NSArray *rows = [role isEqual:@"next"] ? next : prev;
  NSUInteger index = [idx unsignedIntegerValue];
  if (([q[@"currentURI"] isEqual:uri] && [q[@"currentUID"] isEqual:uid]) ||
      hits != 1 || ![hitRole isEqual:role] || index >= rows.count ||
      ![rows[index][@"uri"] isEqual:uri] ||
      ![rows[index][@"uid"] isEqual:uid] || ![hit[@"kind"] isEqual:@"track"] ||
      !QMRowMutationSafe(hit))
    return NO;
  if (purpose == SGAutoDJQueuePublishIncomingMode &&
      (![role isEqual:@"next"] || index ||
       ![hit[@"initialSegment"] isEqual:@YES] ||
       ([q[@"currentURI"] isEqual:uri] && [q[@"currentUID"] isEqual:uid])))
    return NO;
  if (purpose == SGAutoDJQueuePublishFutureRecipe) {
    NSArray *n = next;
    if (![role isEqual:@"next"] || index + 1 >= n.count ||
        ![hit[@"initialSegment"] isEqual:@YES] ||
        ![n[index + 1][@"initialSegment"] isEqual:@YES] ||
        !QMRowMutationSafe(n[index + 1]) ||
        [n[index + 1][@"uid"] isEqual:uid] ||
        ![t[@"adjacentURI"] isEqual:n[index + 1][@"uri"]] ||
        ![t[@"adjacentUID"] isEqual:n[index + 1][@"uid"]] ||
        (t[@"adjacentIteration"] &&
         ![t[@"adjacentIteration"] isEqual:n[index + 1][@"metadata"][@"iteration"]]))
      return NO;
  }
  if (rowsOut)
    *rowsOut = rows;
  if (indexOut)
    *indexOut = index;
  if (rowOut)
    *rowOut = hit;
  return YES;
}
NSData *SGAutoDJOrderedQueueMutationRequest(
    NSData *wire, NSData *template, NSString *currentURI, NSString *currentUID,
    NSString *revision, SGAutoDJQueueMutationPurpose purpose,
    NSDictionary *target, NSDictionary *ownedValues, NSString **error) {
  if (error)
    *error = nil;
  if (![wire isKindOfClass:NSData.class] || wire.length > 4 * 1024 * 1024 ||
      (template && (![template isKindOfClass:NSData.class] ||
                    template.length > 4 * 1024 * 1024)) ||
      purpose < SGAutoDJQueuePublishIncomingMode ||
      purpose > SGAutoDJQueueRestoreOwnedFields)
    return nil;
  NSDictionary *q = QMDecoded(wire, currentURI, currentUID);
  uint64_t rev = 0;
  if (!q || !QMRevision(revision, &rev) ||
      ![q[@"queueRevision"] isEqual:revision]) {
    if (error)
      *error = @"Queue receipt/revision mismatch";
    return nil;
  }
  NSArray *rows = nil;
  NSUInteger index = 0;
  NSDictionary *row = nil;
  if (!QMTarget(q, target, purpose, &rows, &index, &row) ||
      !QMMapSafe(target[@"expectedMetadata"]) ||
      !QMMapSafe(target[@"replacementMetadata"]) ||
      ![row[@"metadata"] isEqual:target[@"expectedMetadata"]]) {
    if (error)
      *error = @"Exact target occurrence or full map mismatch";
    return nil;
  }
  if ((purpose == SGAutoDJQueuePublishIncomingMode &&
       ![row[@"canonicalMode"] isEqual:@"absent"]) ||
      (purpose == SGAutoDJQueuePublishFutureRecipe &&
       ![@[ @"absent", @"auto" ] containsObject:row[@"canonicalMode"]])) {
    if (error)
      *error = @"Existing native mode metadata is conflicting or unknown";
    return nil;
  }
  NSDictionary *before = target[@"expectedMetadata"],
               *after = target[@"replacementMetadata"];
  NSSet *allowed = purpose == SGAutoDJQueuePublishIncomingMode
                       ? [NSSet setWithObject:@"automix.mode"]
                   : purpose == SGAutoDJQueuePublishFutureRecipe
                       ? [NSSet setWithObject:@"automix.auto_transition_recipe"]
                       : [NSSet setWithArray:@[
                           @"automix.mode", @"automix.auto_transition_recipe"
                         ]];
  NSMutableSet *keys = [NSMutableSet setWithArray:before.allKeys];
  [keys addObjectsFromArray:after.allKeys];
  NSUInteger changed = 0;
  for (NSString *k in keys) {
    id a = before[k];
    id b = after[k];
    if ((a == b) || [a isEqual:b])
      continue;
    changed++;
    if (![allowed containsObject:k] ||
        (purpose == SGAutoDJQueueRestoreOwnedFields &&
         ![ownedValues[k] isEqual:a])) {
      if (error)
        *error = @"Metadata diff is outside purpose or ownership proof";
      return nil;
    }
  }
  if (!changed) {
    if (error)
      *error = @"No metadata change";
    return nil;
  }
  if (before[@"vitrine.autodj.transaction"]) {
    if (error)
      *error = @"Queue transaction marker is present";
    return nil;
  }
  if (purpose != SGAutoDJQueueRestoreOwnedFields) {
    for (NSString *k in allowed)
      if (after[k] && ![after[k] length])
        return nil;
    if (purpose == SGAutoDJQueuePublishIncomingMode &&
        (![after[@"automix.mode"] isEqual:@"auto"] ||
         before[@"automix.mode"])) {
      if (error)
        *error = @"Incoming mode publication requires absent mode and auto "
                 @"replacement";
      return nil;
    }
    if (purpose == SGAutoDJQueuePublishFutureRecipe &&
        (before[@"automix.auto_transition_recipe"] ||
         !after[@"automix.auto_transition_recipe"])) {
      if (error)
        *error = @"Future recipe publication requires an absent recipe";
      return nil;
    }
  }
  NSMutableArray *next = nil, *prev = nil;
  if (!QMTop(wire, &next, &prev, NULL))
    return nil;
  NSMutableArray *proj =
      [([target[@"role"] isEqual:@"next"] ? next : prev) mutableCopy];
  for (NSUInteger i = 0; i < proj.count; i++) {
    if (i == index) {
      NSData *edited = QMProvidedEdit(proj[i], before, after);
      if (!edited)
        return nil;
      proj[i] = edited;
    }
  }
  if ([target[@"role"] isEqual:@"next"])
    next = proj;
  else
    prev = proj;
  NSData *request = QMEnvelope(next, prev, rev, template);
  // Decode the finished SetQueue envelope back into GetQueue shape. Require
  // a lossless target map, occurrence, revision and order before dispatch.
  if (!template && purpose == SGAutoDJQueuePublishIncomingMode) {
    QMReader check={request.bytes,request.length,0,NO}; QMField f;
    NSMutableData *projection=[NSMutableData new];
    QMW(projection,8); QMW(projection,rev);
    QMB(projection,2,QMCur(wire));
    NSUInteger n=0,p=0; BOOL revisionSeen=NO;
    while (QMNext(&check,&f)) {
      if (f.field==3 && !f.wire && !revisionSeen && f.integer==rev) {revisionSeen=YES;continue;}
      if (f.wire!=2 || (f.field!=1 && f.field!=2)) return nil;
      NSData *bytes=[NSData dataWithBytes:f.p length:f.n];
      NSArray *expected=f.field==1?next:prev;
      NSUInteger pos=f.field==1?n++:p++;
      if (pos>=expected.count || ![expected[pos] isEqual:bytes]) return nil;
      QMB(projection,f.field+2,bytes);
    }
    NSDictionary *decoded=QMDecoded(projection,currentURI,currentUID);
    NSArray *verified=decoded[@"nextTracks"];
    if (check.bad || !revisionSeen || n!=next.count || p!=prev.count ||
        index>=verified.count || ![verified[index][@"metadata"] isEqual:after] ||
        ![verified[index][@"uid"] isEqual:row[@"uid"]] ||
        ![verified[index][@"uri"] isEqual:row[@"uri"]]) {
      if (error) *error=@"SetQueue incoming mode failed wire readback";
      return nil;
    }
  }
  if (request.length > 4 * 1024 * 1024) {
    if (error)
      *error = @"SetQueue request exceeds the bounded codec size";
    return nil;
  }
  return request;
}
static BOOL QMDerivedReplayProvided(NSData *before, NSData *after, NSSet *allowed,
    NSMutableArray *changed, BOOL *entryOrderChanged, NSString **error);

static NSString *const QMNativeFilterOutCutoff = @"[{\"start_point\":0,\"end_point\":0.5,\"fade_curve\":[{\"x\":0,\"y\":0.5},{\"x\":1,\"y\":0.5}]},{\"start_point\":0.5,\"end_point\":1,\"fade_curve\":[{\"x\":0,\"y\":0.5},{\"x\":0,\"y\":0.5},{\"x\":1,\"y\":1},{\"x\":1,\"y\":1}]}]";
static NSString *const QMNativeFilterFlat = @"[{\"start_point\":0,\"end_point\":1,\"fade_curve\":[{\"x\":0,\"y\":0.5},{\"x\":1,\"y\":0.5}]}]";

static NSArray<NSString *> *QMNativeOutgoingFilterKeys(NSDictionary *expected, NSDictionary *actual,
                                                            NSDictionary *seedProjection) {
  NSString *cutoff = @"audio.fade_out_filter_cutoff_curves";
  NSString *resonance = @"audio.fade_out_filter_resonance_curves";
  // Spotify 9.1.90 materializes catalogue filter 6 on the recipe owner.
  if (![actual[cutoff] isEqual:QMNativeFilterOutCutoff] ||
      ![actual[resonance] isEqual:QMNativeFilterFlat])
    return nil;
  NSMutableDictionary *normalized = [actual mutableCopy];
  if (!seedProjection) {
    if (expected[cutoff] || expected[resonance]) return nil;
    [normalized removeObjectsForKeys:@[cutoff, resonance]];
    return [normalized isEqual:expected] ? @[cutoff, resonance] : nil;
  }

  // The return to the searched track replaces an existing Spotify fade. Bind
  // its materialized timing to the selected recipe and accept only the observed
  // volume 6 and low EQ 4 curve encodings on this outgoing row.
  NSString *start = @"audio.fade_out_start_time";
  NSString *duration = @"audio.fade_out_duration";
  NSString *volume = @"audio.fade_out_curves";
  NSString *eq = @"audio.fade_out_eq_low_gain_curves";
  if (![actual[start] isEqual:seedProjection[@"start"]] ||
      ![actual[duration] isEqual:seedProjection[@"duration"]] ||
      ![actual[volume] isEqual:@"[{\"start_point\":0,\"end_point\":1,\"fade_curve\":[{\"x\":0,\"y\":1},{\"x\":0.6,\"y\":1},{\"x\":0.6,\"y\":0},{\"x\":1,\"y\":0}]}]"] ||
      ![actual[eq] isEqual:@"[{\"start_point\":0,\"end_point\":0.48438,\"fade_curve\":[{\"x\":0,\"y\":0.5},{\"x\":1,\"y\":0.5}]},{\"start_point\":0.48438,\"end_point\":0.5,\"fade_curve\":[{\"x\":0,\"y\":0.5},{\"x\":0.5,\"y\":0.5},{\"x\":0.5,\"y\":0},{\"x\":1,\"y\":0}]},{\"start_point\":0.5,\"end_point\":1,\"fade_curve\":[{\"x\":0,\"y\":0},{\"x\":1,\"y\":0}]}]"] ||
      ![actual[resonance] isEqual:expected[resonance]]) return nil;
  NSArray *keys = @[cutoff, start, duration, volume, eq];
  for (NSString *key in keys) {
    if (!expected[key]) return nil;
    normalized[key] = expected[key];
  }
  return [normalized isEqual:expected] ? keys : nil;
}

NSDictionary *
SGAutoDJOrderedQueueMutationEcho(NSData *beforeWire, NSData *afterWire,
                                 NSString *currentURI, NSString *currentUID,
                                 NSDictionary *target,
                                 NSString *minimumRevision, NSString **error) {
  if (error)
    *error = nil;
  NSDictionary *before = QMDecoded(beforeWire, currentURI, currentUID);
  NSDictionary *after = QMDecoded(afterWire, currentURI, currentUID);
  uint64_t minimum = 0, prior = 0, observed = 0;
  if (!before || !after || !QMRevision(minimumRevision, &minimum) ||
      !QMRevision(before[@"queueRevision"], &prior) || minimum != prior ||
      !QMRevision(after[@"queueRevision"], &observed)) {
    if (error)
      *error = @"Echo receipt or revision invalid";
    return nil;
  }
  NSString *role = target[@"role"], *uri = target[@"uri"],
           *uid = target[@"uid"];
  if (![role isEqual:@"next"] && ![role isEqual:@"previous"]) {
    if (error)
      *error = @"Echo target role invalid";
    return nil;
  }
  NSString *targetKey =
      [role isEqual:@"next"] ? @"nextTracks" : @"previousTracks";
  NSUInteger index = [target[@"rawIndex"] unsignedIntegerValue],
             occurrences = 0;
  for (NSString *key in @[ @"nextTracks", @"previousTracks" ])
    for (NSDictionary *r in before[key])
      if ([r[@"uri"] isEqual:uri] && [r[@"uid"] isEqual:uid])
        ++occurrences;
  if (occurrences != 1 || index >= [before[targetKey] count] ||
      ([before[@"currentURI"] isEqual:uri] &&
       [before[@"currentUID"] isEqual:uid]) ||
      ![before[targetKey][index][@"uri"] isEqual:uri] ||
      ![before[targetKey][index][@"uid"] isEqual:uid] ||
      ![target[@"expectedMetadata"] isKindOfClass:NSDictionary.class] ||
      ![before[targetKey][index][@"metadata"]
          isEqual:target[@"expectedMetadata"]]) {
    if (error)
      *error =
          @"Echo target is missing, ambiguous, or has a different baseline map";
    return nil;
  }
  NSDictionary *replacement = target[@"replacementMetadata"];
  NSDictionary *observedMap = index < [after[targetKey] count] ? after[targetKey][index][@"metadata"] : nil;
  NSArray<NSString *> *materializedFilterKeys = nil;
  if ([target[@"verifyNativeOutgoingFilterProjection"] isEqual:@YES] &&
      [role isEqual:@"next"] && index == 0 && replacement[@"automix.auto_transition_recipe"] &&
      !target[@"expectedMetadata"][@"automix.auto_transition_recipe"]) {
    NSDictionary *seedProjection = [target[@"seedReturnFilterProjection"] isKindOfClass:NSDictionary.class] ?
        target[@"seedReturnFilterProjection"] : nil;
    if (!seedProjection || ([before[@"nextTracks"] count]>1 &&
        [SGAutoDJOrderedManualSeedReturnIteration(before, before[@"nextTracks"][1][@"uri"], 1)
         isEqual:seedProjection[@"iteration"]]))
      materializedFilterKeys = QMNativeOutgoingFilterKeys(replacement, observedMap, seedProjection);
  }
  for (NSString *key in @[ @"nextTracks", @"previousTracks" ]) {
    NSArray *oldRows = before[key], *newRows = after[key];
    if (oldRows.count != newRows.count) {
      if (error)
        *error = @"Echo projection length changed";
      return nil;
    }
    for (NSUInteger i = 0; i < oldRows.count; i++) {
      NSDictionary *old = oldRows[i], *now = newRows[i];
      BOOL hit = [key isEqual:targetKey] && i == index &&
                 [old[@"uri"] isEqual:uri] && [old[@"uid"] isEqual:uid];
      if (![old[@"uri"] isEqual:now[@"uri"]] ||
          ![old[@"uid"] isEqual:now[@"uid"]] ||
          ![old[@"provider"] isEqual:now[@"provider"]] ||
          ![old[@"removed"] isEqual:now[@"removed"]] ||
          ![old[@"blocked"] isEqual:now[@"blocked"]] ||
          !(hit ? (materializedFilterKeys || [now[@"metadata"] isEqual:replacement])
                : [old[@"metadata"] isEqual:now[@"metadata"]])) {
        if (error)
          *error = @"GetQueue echo differs from requested occurrence mutation";
        return nil;
      }
    }
  }
  if (![before[@"currentURI"] isEqual:after[@"currentURI"]] ||
      ![before[@"currentUID"] isEqual:after[@"currentUID"]] ||
      ![before[@"currentMetadata"] isEqual:after[@"currentMetadata"]]) {
    if (error)
      *error = @"Current row changed before echo";
    return nil;
  }
  NSMutableArray *oldNext = nil, *oldPrevious = nil, *newNext = nil,
                 *newPrevious = nil;
  if (!QMTop(beforeWire, &oldNext, &oldPrevious, NULL) ||
      !QMTop(afterWire, &newNext, &newPrevious, NULL) ||
      !(materializedFilterKeys ?
        QMDerivedReplayProvided(QMCur(beforeWire), QMCur(afterWire), [NSSet set], nil, NULL, error) :
        [QMCur(beforeWire) isEqual:QMCur(afterWire)])) {
    if (error)
      *error = @"Raw current/projection could not be compared";
    return nil;
  }
  NSArray *oldProjection = @[ oldNext, oldPrevious ],
          *newProjection = @[ newNext, newPrevious ];
  for (NSUInteger side = 0; side < 2; side++) {
    NSArray *a = oldProjection[side], *b = newProjection[side];
    if (a.count != b.count) {
      if (error)
        *error = @"Raw projection count changed";
      return nil;
    }
    for (NSUInteger i = 0; i < a.count; i++) {
      NSData *expected = a[i];
      BOOL hit = side == ([role isEqual:@"next"] ? 0 : 1) && i == index;
      NSData *actual = b[i];
      if (materializedFilterKeys) {
        if (hit) {
          NSDictionary *baseline = target[@"expectedMetadata"];
          NSData *normalized = QMProvidedEdit(actual, observedMap, baseline);
          NSData *reconstructed = normalized ? QMProvidedEdit(normalized, baseline, observedMap) : nil;
          if (!reconstructed || !QMDerivedReplayProvided(reconstructed, actual, [NSSet set], nil, NULL, error))
            return nil;
          actual = normalized;
        }
        if (!QMDerivedReplayProvided(expected, actual, [NSSet set], nil, NULL, error))
          return nil;
        continue;
      }
      if (hit) {
        expected = QMProvidedEdit(expected, target[@"expectedMetadata"],
                                  target[@"replacementMetadata"]);
        if (!expected)
          return nil;
      }
      if (![expected isEqual:b[i]]) {
        if (error)
          *error = @"Unchanged opaque row bytes differ";
        return nil;
      }
    }
  }
  return @{
    @"echoed" : @YES,
    @"rendererVerified" : @NO,
    @"priorRevision" : before[@"queueRevision"],
    @"queueRevision" : after[@"queueRevision"],
    @"targetRole" : role,
    @"targetIdentity" : @[ uri, uid ],
    @"targetRawIndex" : @(index),
    @"materializedFilterKeys" : materializedFilterKeys ?: @[],
    @"targetOpaqueFieldsVerified" : @YES
  };
}

static NSDictionary *QMDerivedReplayMapEntry(NSData *wire) {
  QMReader r={wire.bytes,wire.length,0,NO};QMField f;NSString *key=nil,*value=nil;NSData *valueLengthEncoding=nil;
  NSMutableArray *structure=[NSMutableArray array];
  while(r.at<r.n){NSUInteger start=r.at;if(!QMNext(&r,&f))return nil;
    if(f.field==1||f.field==2){if(f.wire!=2)return nil;NSString *text=QMS(f);if(!text)return nil;
      NSData *raw=[NSData dataWithBytes:r.p+start length:r.at-start];
      if(f.field==1){if(key)return nil;key=text;[structure addObject:@{@"kind":@"key",@"raw":raw}];}
      else{if(value)return nil;value=text;QMReader prefix={raw.bytes,raw.length,0,NO};uint64_t tag=0;
        if(!QMVarint(&prefix,&tag)||tag!=((uint64_t)2<<3|2)){return nil;}
        NSUInteger tagLength=prefix.at;uint64_t encodedLength=0;
        if(!QMVarint(&prefix,&encodedLength)||encodedLength!=f.n||prefix.bad)return nil;
        valueLengthEncoding=[raw subdataWithRange:NSMakeRange(tagLength,prefix.at-tagLength)];
        NSMutableData *canonicalLength=[NSMutableData data];QMW(canonicalLength,encodedLength);
        if(![canonicalLength isEqual:valueLengthEncoding])return nil;
        [structure addObject:@{@"kind":@"value",@"tag":[raw subdataWithRange:NSMakeRange(0,tagLength)]}];}
    }else [structure addObject:@{@"kind":@"opaque",@"raw":[NSData dataWithBytes:r.p+start length:r.at-start]}];
  }
  if(r.bad||!key.length||!value)return nil;
  return @{ @"key":key,@"value":value,@"valueLengthEncoding":valueLengthEncoding,@"structure":structure };
}
static BOOL QMDerivedReplayEntryStructureEqual(NSArray *a,NSArray *b){
  if(a.count!=b.count)return NO;
  for(NSUInteger i=0;i<a.count;++i){NSDictionary*x=a[i],*y=b[i];
    if(![x[@"kind"]isEqual:y[@"kind"]])return NO;
    NSString *field=[x[@"kind"]isEqual:@"value"]?@"tag":@"raw";
    if(![x[field]isEqual:y[field]])return NO;
  }
  return YES;
}

static BOOL QMDerivedReplayTrack(NSData *before,NSData *after,NSSet *allowed,
    NSMutableArray *changed,BOOL *entryOrderChanged,NSString **error) {
  QMReader a={before.bytes,before.length,0,NO},b={after.bytes,after.length,0,NO};
  QMField fa,fb;NSMutableArray *af=[NSMutableArray array],*bf=[NSMutableArray array];
  while(a.at<a.n){NSUInteger start=a.at;if(!QMNext(&a,&fa)){if(error)*error=@"Malformed protobuf track";return NO;}[af addObject:@{ @"field":@(fa.field),@"wire":@(fa.wire),@"raw":[NSData dataWithBytes:a.p+start length:a.at-start],@"payload":fa.wire==2?[NSData dataWithBytes:fa.p length:fa.n]:[NSData data] }];}
  while(b.at<b.n){NSUInteger start=b.at;if(!QMNext(&b,&fb)){if(error)*error=@"Malformed protobuf track";return NO;}[bf addObject:@{ @"field":@(fb.field),@"wire":@(fb.wire),@"raw":[NSData dataWithBytes:b.p+start length:b.at-start],@"payload":fb.wire==2?[NSData dataWithBytes:fb.p length:fb.n]:[NSData data] }];}
  if(a.bad||b.bad||af.count!=bf.count){if(error)*error=@"Track field layout changed";return NO;}
  NSMutableDictionary *am=[NSMutableDictionary dictionary],*bm=[NSMutableDictionary dictionary];
  NSMutableArray *ao=[NSMutableArray array],*bo=[NSMutableArray array];
  for(NSUInteger i=0;i<af.count;i++){
    NSDictionary *x=af[i],*y=bf[i];NSUInteger field=[x[@"field"]unsignedIntegerValue];
    if(![x[@"field"]isEqual:y[@"field"]]||![x[@"wire"]isEqual:y[@"wire"]]){if(error)*error=@"Track field order changed";return NO;}
    if(field!=3){if(![x[@"raw"]isEqual:y[@"raw"]]){if(error)*error=@"Track identity or opaque field changed";return NO;}continue;}
    NSDictionary *xe=QMDerivedReplayMapEntry(x[@"payload"]),*ye=QMDerivedReplayMapEntry(y[@"payload"]);
    if(!xe||!ye){if(error)*error=@"Malformed or duplicate metadata map entry";return NO;}
    NSString *key=xe[@"key"],*newKey=ye[@"key"];
    if(am[key]||bm[newKey]){if(error)*error=@"Duplicate metadata map key";return NO;}
    am[key]=xe;bm[newKey]=ye;[ao addObject:key];[bo addObject:newKey];
  }
  if(am.count!=bm.count||![[NSSet setWithArray:am.allKeys]isEqual:[NSSet setWithArray:bm.allKeys]]){
    if(error)*error=@"Metadata keys were added or removed";return NO;
  }
  if(entryOrderChanged&&![ao isEqual:bo])*entryOrderChanged=YES;
  for(NSString *key in am){NSDictionary *x=am[key],*y=bm[key];
    if(!QMDerivedReplayEntryStructureEqual(x[@"structure"],y[@"structure"])){
      if(error)*error=@"Metadata entry opaque fields or encoding changed";return NO;
    }
    if([x[@"value"]isEqual:y[@"value"]]&&![x[@"valueLengthEncoding"]isEqual:y[@"valueLengthEncoding"]]){
      if(error)*error=@"Unchanged metadata value wire encoding changed";return NO;
    }
    if(![x[@"value"]isEqual:y[@"value"]]){
      if(![allowed containsObject:key]){if(error)*error=[NSString stringWithFormat:@"Unexpected metadata value changed: %@",key];return NO;}
      [changed addObject:key];
    }
  }
  return YES;
}

static BOOL QMDerivedReplayProvided(NSData *before,NSData *after,NSSet *allowed,
    NSMutableArray *changed,BOOL *entryOrderChanged,NSString **error) {
  QMReader a={before.bytes,before.length,0,NO},b={after.bytes,after.length,0,NO};
  QMField fa,fb;NSMutableArray *af=[NSMutableArray array],*bf=[NSMutableArray array];
  while(a.at<a.n){NSUInteger start=a.at;if(!QMNext(&a,&fa)){if(error)*error=@"Malformed protobuf provided row";return NO;}[af addObject:@{ @"field":@(fa.field),@"wire":@(fa.wire),@"raw":[NSData dataWithBytes:a.p+start length:a.at-start],@"payload":fa.wire==2?[NSData dataWithBytes:fa.p length:fa.n]:[NSData data] }];}
  while(b.at<b.n){NSUInteger start=b.at;if(!QMNext(&b,&fb)){if(error)*error=@"Malformed protobuf provided row";return NO;}[bf addObject:@{ @"field":@(fb.field),@"wire":@(fb.wire),@"raw":[NSData dataWithBytes:b.p+start length:b.at-start],@"payload":fb.wire==2?[NSData dataWithBytes:fb.p length:fb.n]:[NSData data] }];}
  if(a.bad||b.bad||af.count!=bf.count){if(error)*error=@"Provided row field layout changed";return NO;}
  BOOL foundTrack=NO;
  for(NSUInteger i=0;i<af.count;i++){
    NSDictionary *x=af[i],*y=bf[i];NSUInteger field=[x[@"field"]unsignedIntegerValue];
    if(![x[@"field"]isEqual:y[@"field"]]||![x[@"wire"]isEqual:y[@"wire"]]){if(error)*error=@"Provider or row field order changed";return NO;}
    if(field==1){if(foundTrack||!QMDerivedReplayTrack(x[@"payload"],y[@"payload"],allowed,changed,entryOrderChanged,error))return NO;foundTrack=YES;}
    else if(![x[@"raw"]isEqual:y[@"raw"]]){if(error)*error=@"Provider, removed/blocked, or opaque row field changed";return NO;}
  }
  if(!foundTrack){if(error)*error=@"Provided row omitted its track";return NO;}
  return YES;
}

// A native filter may materialize two curve entries on the selected row.
// Normalize only that exact observed pair for the existing strict comparison.
static NSData *QMNormalizeDerivedFilter(NSData *row, NSDictionary *before, NSDictionary *after,
    BOOL outgoing, NSMutableArray *changed, BOOL *entryOrderChanged, NSString **error) {
  NSString *cutoff = outgoing ? @"audio.fade_out_filter_cutoff_curves" : @"audio.fade_in_filter_cutoff_curves";
  NSString *resonance = outgoing ? @"audio.fade_out_filter_resonance_curves" : @"audio.fade_in_filter_resonance_curves";
  if (before[cutoff] || before[resonance] ||
      ![after[cutoff] isEqual:outgoing ? QMNativeFilterOutCutoff : QMNativeFilterFlat] ||
      ![after[resonance] isEqual:QMNativeFilterFlat]) return row;
  NSMutableDictionary *stripped = [after mutableCopy];
  [stripped removeObjectsForKeys:@[cutoff, resonance]];
  NSData *normalized = QMProvidedEdit(row, after, stripped);
  NSData *reconstructed = normalized ? QMProvidedEdit(normalized, stripped, after) : nil;
  if (!reconstructed ||
      !QMDerivedReplayProvided(reconstructed, row, [NSSet set], nil, entryOrderChanged, error)) return nil;
  [changed addObjectsFromArray:@[cutoff, resonance]];
  return normalized;
}

// A phrase plan carries the exact gain envelopes in its preset. Spotify
// materializes them as JSON, rounded to five decimals, on the pair's two
// rows. A change in which EQ bands are present is valid only when every
// emitted point agrees with the exact recipe already on CURRENT.
static NSData *QMOnlyCurveMessage(NSData *bytes, uint32_t tag) {
  QMReader reader={bytes.bytes,bytes.length,0,NO};
  QMField field; NSData *found=nil;
  while (QMNext(&reader,&field)) {
    if (field.field!=tag) continue;
    if (field.wire!=2 || !field.n || found) return nil;
    found=[NSData dataWithBytes:field.p length:field.n];
  }
  return reader.bad ? nil : found;
}
static BOOL QMCurveCoordinate(QMField f,id n) {
  if(f.wire!=1 || f.n!=8 || ![n isKindOfClass:NSNumber.class] ||
     CFGetTypeID((__bridge CFTypeRef)n)==CFBooleanGetTypeID()) return NO;
  double v; memcpy(&v,f.p,sizeof(v));
  return isfinite(v) && v>=0. && v<=1. && [n doubleValue]>=0. && [n doubleValue]<=1. &&
         fabs([n doubleValue]-v)<=.0000051;
}
static BOOL QMCurveMatches(NSData *curve,NSString *json) {
  if(!curve.length || curve.length>4096 || ![json isKindOfClass:NSString.class] ||
     !json.length || json.length>8192) return NO;
  NSArray *parts=[NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding]
                                               options:0 error:NULL];
  if(![parts isKindOfClass:NSArray.class] || !parts.count || parts.count>8) return NO;
  QMReader curves={curve.bytes,curve.length,0,NO};
  QMField f;
  for (NSDictionary *part in parts) {
    if (![part isKindOfClass:NSDictionary.class] || part.count!=3 ||
        !QMNext(&curves,&f) || f.field!=1 || f.wire!=2) return NO;
    NSArray *points=part[@"fade_curve"];
    if (![points isKindOfClass:NSArray.class] || points.count<2 || points.count>24) return NO;
    QMReader segment={f.p,f.n,0,NO};
    for (NSDictionary *pair in points) {
      if (![pair isKindOfClass:NSDictionary.class] || pair.count!=2 ||
          !QMNext(&segment,&f) || f.field!=1 || f.wire!=2) return NO;
      QMReader point={f.p,f.n,0,NO};
      if (!QMNext(&point,&f) || f.field!=1 || !QMCurveCoordinate(f,pair[@"x"]) ||
          !QMNext(&point,&f) || f.field!=2 || !QMCurveCoordinate(f,pair[@"y"]) || point.at!=point.n) return NO;
    }
    if (!QMNext(&segment,&f) || f.field!=2 || !QMCurveCoordinate(f,part[@"start_point"]) ||
        !QMNext(&segment,&f) || f.field!=3 || !QMCurveCoordinate(f,part[@"end_point"]) ||
        segment.at!=segment.n) return NO;
  }
  return curves.at==curves.n;
}

static BOOL QMPhraseEnvelopesMatch(NSDictionary *plan, NSDictionary *old, NSDictionary *current,
                                   NSDictionary *incoming) {
  NSString *recipe=plan[@"recipe"];
  if (![recipe isKindOfClass:NSString.class] || !recipe.length || recipe.length>65536 ||
      ![old[@"automix.auto_transition_recipe"] isEqual:recipe] ||
      ![current[@"automix.auto_transition_recipe"] isEqual:recipe] ||
      ![plan[@"dj"][@"smoothEQ"] boolValue] || ![plan[@"dj"][@"gainPolicy"] isEqual:@"phrase-power"]) return NO;
  NSData *preset=QMOnlyCurveMessage([[NSData alloc] initWithBase64EncodedString:recipe options:0],2);
  for (unsigned side=0; side<2; ++side) {
    NSDictionary *row=side ? incoming : current;
    NSString *prefix=side ? @"audio.fade_in_" : @"audio.fade_out_";
    if(!QMCurveMatches(QMOnlyCurveMessage(preset,6+side),row[[prefix stringByAppendingString:@"curves"]])) return NO;
    NSData *eq=QMOnlyCurveMessage(preset,8+side);
    unsigned band=0;
    for (NSString *key in @[@"eq_low_gain_curves",@"eq_mid_gain_curves",@"eq_high_gain_curves"])
      if (!QMCurveMatches(QMOnlyCurveMessage(eq,++band),row[[prefix stringByAppendingString:key]])) return NO;
  }
  return YES;
}

// Only normalize the comparison copy. Retain the exact wire images for the
// subsequent active-player baseline check. A round trip must reproduce the
// real row including all non-audio fields and opaque entry data.
static NSData *QMComparePhraseBands(NSData *row,NSDictionary *before,NSDictionary *after,
                                    BOOL outgoing,NSMutableArray *changed,BOOL *order,NSString **error) {
  NSString *prefix=outgoing ? @"audio.fade_out_" : @"audio.fade_in_";
  NSMutableDictionary *compare=[after mutableCopy];
  for (NSString *name in @[@"eq_low_gain_curves",@"eq_mid_gain_curves",@"eq_high_gain_curves"]) {
    NSString *key=[prefix stringByAppendingString:name];
    if ([after[key] isEqual:before[key]]) continue;
    compare[key]=before[key];
    [changed addObject:key];
  }
  NSString *cutoff=[prefix stringByAppendingString:@"filter_cutoff_curves"];
  NSString *resonance=[prefix stringByAppendingString:@"filter_resonance_curves"];
  if (before[cutoff] && !after[cutoff] && !after[resonance] && [before[resonance] isEqual:QMNativeFilterFlat]) {
    NSString *fall=@"[{\"start_point\":0,\"end_point\":0.5,\"fade_curve\":[{\"x\":0,\"y\":0.5},{\"x\":1,\"y\":0.5}]},{\"start_point\":0.5,\"end_point\":1,\"fade_curve\":[{\"x\":0,\"y\":0.5},{\"x\":0,\"y\":0.5},{\"x\":1,\"y\":0},{\"x\":1,\"y\":0}]}]";
    if ([before[cutoff] isEqual:QMNativeFilterFlat] ||
        (outgoing && ([before[cutoff] isEqual:fall] || [before[cutoff] isEqual:QMNativeFilterOutCutoff]))) {
      compare[cutoff]=before[cutoff]; compare[resonance]=before[resonance];
      [changed addObjectsFromArray:@[cutoff,resonance]];
    }
  }
  if (![compare isEqual:after]) {
    NSData *normalized=QMProvidedEdit(row,after,compare);
    NSData *roundTrip=normalized ? QMProvidedEdit(normalized,compare,after) : nil;
    if (!roundTrip || !QMDerivedReplayProvided(roundTrip,row,[NSSet set],nil,order,error)) return nil;
    row=normalized;
  }
  // A native default filter can materialize on the very same update.
  // Retain the exact cutoff/resonance check and its own round trip.
  return QMNormalizeDerivedFilter(row,before,compare,outgoing,changed,order,error);
}

// Keep queue preservation separate from the native timing echoed by GetQueue.
static NSDictionary *QMDerivedReplayTiming(NSDictionary *current, NSDictionary *next) {
  NSDictionary *fields = @{
      @"startAms": current[@"audio.fade_out_start_time"] ?: NSNull.null,
      @"durationMs": current[@"audio.fade_out_duration"] ?: NSNull.null,
      @"startBms": next[@"audio.fade_in_start_time"] ?: NSNull.null,
      @"overlapMs": next[@"audio.fade_overlap"] ?: NSNull.null,
      @"incomingFadeMs": next[@"audio.fade_in_duration"] ?: NSNull.null };
  NSMutableDictionary *timing = [NSMutableDictionary dictionary];
  for (NSString *field in fields) {
    uint64_t value = 0;
    if (QMRevision(fields[field], &value) && value <= 86400000)
      timing[field] = @(value);
  }
  return [timing copy];
}

NSDictionary *SGAutoDJOrderedQueueDerivedReplayComparison(NSData *before,NSData *after,
    NSString *currentURI,NSString *currentUID,NSString *nextURI,NSString *nextUID,
    NSString *revision,NSDictionary *plannedTiming,NSString **error) {
  if(error)*error=nil;
  NSSet *currentAllowed=[NSSet setWithArray:@[@"audio.fade_out_start_time",@"audio.fade_out_duration",
      @"audio.fade_out_curves",@"audio.fade_out_eq_low_gain_curves",@"audio.fade_out_filter_cutoff_curves"]];
  NSSet *nextAllowed=[NSSet setWithArray:@[@"audio.fade_in_duration",@"audio.fade_overlap",@"audio.fade_in_curves",
      @"audio.fade_in_eq_low_gain_curves",@"audio.fade_in_filter_cutoff_curves",@"audio.speed_automation"]];
  NSDictionary *a=QMDecoded(before,currentURI,currentUID),*b=QMDecoded(after,currentURI,currentUID);
  uint64_t expected=0,ar=0,br=0;
  if(![currentURI isKindOfClass:NSString.class]||!currentURI.length||! [currentUID isKindOfClass:NSString.class]||!currentUID.length||
     ![nextURI isKindOfClass:NSString.class]||!nextURI.length||![nextUID isKindOfClass:NSString.class]||!nextUID.length||
     !a||!b||![a[@"currentProvider"] isEqual:@"context"]||![b[@"currentProvider"] isEqual:@"context"]||
     ![a[@"currentStructurallyComplete"] isEqual:@YES]||![b[@"currentStructurallyComplete"] isEqual:@YES]||
     ![a[@"currentComplete"] isEqual:@YES]||![b[@"currentComplete"] isEqual:@YES]||
     !QMRevision(revision,&expected)||!QMRevision(a[@"queueRevision"],&ar)||
     !QMRevision(b[@"queueRevision"],&br)||ar!=expected||br!=expected){
    if(error)*error=@"Queue decode, CURRENT identity, or exact revision failed";return nil;
  }
  NSArray *an=a[@"nextTracks"],*bn=b[@"nextTracks"];
  if(!an.count||!bn.count||![an[0][@"uri"]isEqual:nextURI]||![an[0][@"uid"]isEqual:nextUID]||
     ![bn[0][@"uri"]isEqual:nextURI]||![bn[0][@"uid"]isEqual:nextUID]||
     ![an[0][@"provider"]isEqual:@"queue"]||![bn[0][@"provider"]isEqual:@"queue"]||
     ![an[0][@"structurallyComplete"]isEqual:@YES]||![bn[0][@"structurallyComplete"]isEqual:@YES]||
     ![an[0][@"canonicalMode"]isEqual:@"absent"]||![bn[0][@"canonicalMode"]isEqual:@"absent"]||
     an[0][@"metadata"][@"vitrine.autodj.transaction"]||bn[0][@"metadata"][@"vitrine.autodj.transaction"]){
    if(error)*error=@"Exact manual NEXT[0] identity or absent-mode condition failed";return nil;
  }
  NSDictionary *timingAfter=QMDerivedReplayTiming(b[@"currentMetadata"],bn[0][@"metadata"]);
  NSNumber *incomingFade=timingAfter[@"incomingFadeMs"];
  BOOL plannedTimingMatches=[timingAfter[@"startAms"] isEqual:plannedTiming[@"startAms"]]&&
      [timingAfter[@"startBms"] isEqual:plannedTiming[@"startBms"]]&&
      [timingAfter[@"durationMs"] isEqual:plannedTiming[@"durationMs"]]&&
      [timingAfter[@"overlapMs"] isEqual:plannedTiming[@"durationMs"]]&&
      incomingFade.unsignedLongLongValue>=250&&incomingFade.unsignedLongLongValue<=32000;
  if(plannedTimingMatches)
    nextAllowed=[nextAllowed setByAddingObject:@"audio.fade_in_start_time"];
  BOOL phrase=plannedTimingMatches && QMPhraseEnvelopesMatch(plannedTiming,a[@"currentMetadata"],
                                                              b[@"currentMetadata"],bn[0][@"metadata"]);
  QMReader ardr={before.bytes,before.length,0,NO},brdr={after.bytes,after.length,0,NO};
  NSMutableArray *af=[NSMutableArray array],*bf=[NSMutableArray array];QMField x,y;
  while(ardr.at<ardr.n){NSUInteger st=ardr.at;if(!QMNext(&ardr,&x)){if(error)*error=@"Malformed top-level queue protobuf";return nil;}[af addObject:@{@"field":@(x.field),@"wire":@(x.wire),@"raw":[NSData dataWithBytes:ardr.p+st length:ardr.at-st],@"payload":x.wire==2?[NSData dataWithBytes:x.p length:x.n]:[NSData data],@"integer":@(x.integer)}];}
  while(brdr.at<brdr.n){NSUInteger st=brdr.at;if(!QMNext(&brdr,&y)){if(error)*error=@"Malformed top-level queue protobuf";return nil;}[bf addObject:@{@"field":@(y.field),@"wire":@(y.wire),@"raw":[NSData dataWithBytes:brdr.p+st length:brdr.at-st],@"payload":y.wire==2?[NSData dataWithBytes:y.p length:y.n]:[NSData data],@"integer":@(y.integer)}];}
  if(ardr.bad||brdr.bad||af.count!=bf.count){if(error)*error=@"Top-level queue field count changed";return nil;}
  NSUInteger nextIndex=0,currentCount=0;BOOL orderChanged=NO;NSMutableArray *currentChanged=[NSMutableArray array],*nextChanged=[NSMutableArray array];
  for(NSUInteger i=0;i<af.count;i++){
    NSDictionary *u=af[i],*v=bf[i];NSUInteger field=[u[@"field"]unsignedIntegerValue];
    if(![u[@"field"]isEqual:v[@"field"]]||![u[@"wire"]isEqual:v[@"wire"]]){if(error)*error=@"Top-level field order or wire type changed";return nil;}
    if(field==1){if(![u[@"integer"]isEqual:v[@"integer"]]||![u[@"raw"]isEqual:v[@"raw"]]){if(error)*error=@"Queue revision changed";return nil;}}
    else if(field==2){
      NSData *row=v[@"payload"];
      if(phrase)
        row=QMComparePhraseBands(row,a[@"currentMetadata"],b[@"currentMetadata"],YES,currentChanged,&orderChanged,error);
      else if(plannedTimingMatches)
        row=QMNormalizeDerivedFilter(row,a[@"currentMetadata"],b[@"currentMetadata"],YES,currentChanged,&orderChanged,error);
      if(++currentCount>1||!row||!QMDerivedReplayProvided(u[@"payload"],row,currentAllowed,currentChanged,&orderChanged,error))return nil;
    }else if(field==3){
      BOOL target=nextIndex==0;
      NSData *row=v[@"payload"];
      if(target&&phrase)
        row=QMComparePhraseBands(row,an[0][@"metadata"],bn[0][@"metadata"],NO,nextChanged,&orderChanged,error);
      else if(target&&plannedTimingMatches)
        row=QMNormalizeDerivedFilter(row,an[0][@"metadata"],bn[0][@"metadata"],NO,nextChanged,&orderChanged,error);
      if(!row||!QMDerivedReplayProvided(u[@"payload"],row,target?nextAllowed:[NSSet set],target?nextChanged:nil,&orderChanged,error))return nil;
      ++nextIndex;
    }else if(field==4){if(!QMDerivedReplayProvided(u[@"payload"],v[@"payload"],[NSSet set],nil,&orderChanged,error))return nil;}
    else if(![u[@"raw"]isEqual:v[@"raw"]]){if(error)*error=@"Opaque top-level queue field changed";return nil;}
  }
  if(currentCount!=1||!nextIndex){if(error)*error=@"Queue omitted CURRENT or NEXT rows";return nil;}
  [currentChanged sortUsingSelector:@selector(compare:)];[nextChanged sortUsingSelector:@selector(compare:)];
  return @{ @"compared":@YES,@"rendererVerified":@NO,@"queueRevision":revision,
      @"currentIdentity":@[currentURI,currentUID],@"nextIdentity":@[nextURI,nextUID],
      @"changedCurrentKeys":currentChanged,@"changedNextKeys":nextChanged,
      @"timingBefore":QMDerivedReplayTiming(a[@"currentMetadata"],an[0][@"metadata"]),
      @"timingAfter":timingAfter,@"plannedTimingEchoVerified":@(plannedTimingMatches),
      @"changedFieldCount":@(currentChanged.count+nextChanged.count),
      @"metadataEntryOrderTolerated":@(orderChanged),@"uniqueMetadataKeysRequired":@YES,
      @"opaqueFieldsPreserved":@YES,@"rowOrderPreserved":@YES,
      @"nonAllowlistedMetadataUnchanged":@YES,@"revisionUnchanged":@YES };
}

NSData *SGAutoDJOrderedQueueReplayRequest(NSData *response, NSString *currentURI,
                                           NSString *currentUID, NSString *revision,
                                           NSString **error) {
  if (error)
    *error = nil;
  NSDictionary *queue = QMDecoded(response, currentURI, currentUID);
  uint64_t parsedRevision = 0;
  NSMutableArray *next = nil, *previous = nil;
  if (!queue || !QMRevision(revision, &parsedRevision) ||
      ![queue[@"queueRevision"] isEqual:revision] || !QMCur(response) ||
      !QMTop(response, &next, &previous, NULL)) {
    if (error)
      *error = @"Replay needs a complete exact GetQueue snapshot and revision";
    return nil;
  }
  // No metadata diff is permitted here. Copy supported NEXT/PREV row bytes
  // and order exactly; CURRENT is excluded by SetQueue and checked by echo.
  NSData *request = QMEnvelope(next, previous, parsedRevision, nil);
  if (!request || request.length > 4 * 1024 * 1024) {
    if (error)
      *error = @"Replay projection exceeds the bounded SetQueue codec";
    return nil;
  }
  return request;
}

// This is a permutation of opaque station rows, not a metadata mutation.
// The extra successor after the promoted row also needs a free incoming
// edge. Require the full prefix to be Spotify's suggestions from one seed.
static BOOL QMClubWindow(NSDictionary *queue, NSUInteger index) {
    NSArray *rows=queue[@"nextTracks"];
    if ((index!=2 && index!=3) || rows.count<=index+1 ||
        ![queue[@"nextProjectionComplete"] isEqual:@YES] ||
        ![queue[@"currentComplete"] isEqual:@YES] ||
        !([queue[@"currentProvider"] isEqual:@"context"] || [queue[@"currentProvider"] isEqual:@"autoplay"])) return NO;
    NSString *station=rows[0][@"metadata"][@"context_uri"];
    if (![station hasPrefix:@"spotify:station:"] || station.length<=16) return NO;
    if ([queue[@"currentProvider"] isEqual:@"context"] &&
        !SGAutoDJAutoplayStationMatchesContext(station,queue[@"currentURI"]) &&
        !SGAutoDJAutoplayStationMatchesContext(station,queue[@"currentMetadata"][@"context_uri"])) return NO;
    if ([queue[@"currentProvider"] isEqual:@"autoplay"] &&
        (![queue[@"currentMetadata"][@"context_uri"] isEqual:station] ||
         ![queue[@"currentMetadata"][@"autoplay.is_autoplay"] isEqual:@"true"])) return NO;
    NSMutableSet *ids=[NSMutableSet setWithObject:queue[@"currentUID"]];
    NSMutableSet *uris=[NSMutableSet setWithObject:queue[@"currentURI"]];
    for (NSUInteger i=0;i<=index+1;i++) {
        NSDictionary *row=rows[i], *m=row[@"metadata"];
        if (!QMRowMutationSafe(row) || ![row[@"provider"] isEqual:@"autoplay"] ||
            ![row[@"initialSegment"] isEqual:@YES] || ![row[@"rawIndex"] isEqual:@(i)] ||
            ![row[@"structurallyComplete"] isEqual:@YES] ||
            ![m[@"context_uri"] isEqual:station] || ![m[@"autoplay.is_autoplay"] isEqual:@"true"] ||
            (m[@"is_queued"] && ![m[@"is_queued"] isEqual:@"false"]) ||
            (m[@"manually_queued"] && ![m[@"manually_queued"] isEqual:@"false"]) || m[@"queued_by"] ||
            (m[@"collection.is_banned"] && ![m[@"collection.is_banned"] isEqual:@"false"]) ||
            m[@"vitrine.autodj.transaction"] || m[@"automix.auto_transition_recipe"] ||
            [ids containsObject:row[@"uid"]] || [uris containsObject:row[@"uri"]]) return NO;
        for (NSString *key in m)
            if ([key hasPrefix:@"audio.fade_out"] ||
                (i && ([key hasPrefix:@"audio.fade_"] || [key hasPrefix:@"automix."]))) return NO;
        [ids addObject:row[@"uid"]]; [uris addObject:row[@"uri"]];
    }
    // A second projection of any affected occurrence is ambiguous.
    for (NSUInteger i=index+2;i<rows.count;i++)
        if ([ids containsObject:rows[i][@"uid"]]) return NO;
    for (NSDictionary *row in queue[@"previousTracks"])
        if ([ids containsObject:row[@"uid"]]) return NO;
    return YES;
}

static BOOL QMClubProjection(NSDictionary *witness, NSMutableArray **next, NSMutableArray **previous,
                             uint64_t *revision) {
    NSData *wire=witness[@"setQueueSourceWire"];
    if (![wire isKindOfClass:NSData.class] || !wire.length || wire.length>4*1024*1024 ||
        ![witness[@"currentURI"] isKindOfClass:NSString.class] ||
        ![witness[@"currentUID"] isKindOfClass:NSString.class]) return NO;
    NSDictionary *q=QMDecoded(wire,witness[@"currentURI"],witness[@"currentUID"]);
    if (!q || ![q[@"queueRevision"] isEqual:witness[@"queueRevision"]] ||
        ![q[@"nextTracks"] isEqual:witness[@"nextTracks"]] ||
        ![q[@"previousTracks"] isEqual:witness[@"previousTracks"]] ||
        ![q[@"currentMetadata"] isEqual:witness[@"currentMetadata"]] ||
        ![q[@"currentProvider"] isEqual:witness[@"currentProvider"]] ||
        ![q[@"currentComplete"] isEqual:witness[@"currentComplete"]] ||
        !QMCur(wire) || !QMTop(wire,next,previous,revision) ||
        (*next).count!=[q[@"nextTracks"] count] || (*previous).count!=[q[@"previousTracks"] count]) return NO;
    return YES;
}

static void QMClubPromote(NSMutableArray *rows, NSUInteger index) {
    NSData *winner=rows[index];
    [rows removeObjectAtIndex:index];
    [rows insertObject:winner atIndex:1];
}

NSData *SGAutoDJOrderedClubRequest(NSDictionary *witness, NSUInteger sourceIndex) {
    uint64_t rev=0;
    NSMutableArray *next=nil, *previous=nil;
    if (!QMClubProjection(witness,&next,&previous,&rev) || !rev ||
        !QMClubWindow(witness,sourceIndex)) return nil;
    QMClubPromote(next,sourceIndex);
    NSData *request=QMEnvelope(next,previous,rev,nil);
    return request.length<=4*1024*1024 ? request : nil;
}

BOOL SGAutoDJOrderedClubEcho(NSDictionary *before, NSDictionary *after, NSUInteger sourceIndex) {
    uint64_t r0=0,r1=0;
    NSMutableArray *n0=nil,*n1=nil,*p0=nil,*p1=nil;
    if (![before[@"boundIdentity"] isEqual:after[@"boundIdentity"]] ||
        [after[@"acceptedGeneration"] unsignedLongLongValue]<=[before[@"acceptedGeneration"] unsignedLongLongValue] ||
        !QMClubProjection(before,&n0,&p0,&r0) || !QMClubProjection(after,&n1,&p1,&r1) ||
        r0==r1 || !QMClubWindow(before,sourceIndex) ||
        ![QMCur(before[@"setQueueSourceWire"]) isEqual:QMCur(after[@"setQueueSourceWire"])]) return NO;
    QMClubPromote(n0,sourceIndex);
    return [n0 isEqual:n1] && [p0 isEqual:p1];
}
