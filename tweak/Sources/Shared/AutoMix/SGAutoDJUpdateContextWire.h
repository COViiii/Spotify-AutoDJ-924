#ifndef SG_AUTO_DJ_UPDATE_CONTEXT_WIRE_H
#define SG_AUTO_DJ_UPDATE_CONTEXT_WIRE_H

#include <stddef.h>
#include <stdint.h>

// Strict, allocation-free envelope reader for ESPUpdateContext. It returns byte
// ranges into the original request so callers can retain field 2 exactly,
// including unknown Context fields. This is observation only; it never encodes.
typedef struct {
    size_t sessionOffset, sessionLength;
    size_t contextOffset, contextLength, contextFieldOffset;
} SGAutoDJUpdateContextWire;

static int SGAutoDJUpdateContextVarint(const uint8_t *bytes, size_t length,
                                       size_t *position, uint64_t *value) {
    uint64_t result = 0;
    for (unsigned i = 0; i < 10 && *position < length; ++i) {
        uint8_t byte = bytes[(*position)++];
        if (i == 9 && byte > 1) return 0;
        result |= (uint64_t)(byte & 0x7f) << (i * 7);
        if (!(byte & 0x80)) { *value = result; return 1; }
    }
    return 0;
}

static int SGAutoDJInspectUpdateContext(const uint8_t *bytes, size_t length,
                                      SGAutoDJUpdateContextWire *result) {
    if (!bytes || !result || !length || length > 1024u * 1024u) return 0;
    SGAutoDJUpdateContextWire parsed = {0};
    size_t position = 0;
    unsigned fields = 0;
    while (position < length) {
        if (++fields > 128) return 0;
        size_t fieldOffset = position;
        uint64_t tag = 0;
        if (!SGAutoDJUpdateContextVarint(bytes, length, &position, &tag)) return 0;
        uint64_t number = tag >> 3;
        unsigned wire = (unsigned)(tag & 7);
        if (!number || number > 0x1fffffff || wire == 3 || wire == 4 || wire > 5) return 0;
        size_t valueOffset = position, valueLength = 0;
        if (wire == 0) {
            uint64_t ignored = 0;
            if (!SGAutoDJUpdateContextVarint(bytes, length, &position, &ignored)) return 0;
        } else if (wire == 1 || wire == 5) {
            valueLength = wire == 1 ? 8 : 4;
            if (valueLength > length - position) return 0;
            position += valueLength;
        } else {
            uint64_t encodedLength = 0;
            if (!SGAutoDJUpdateContextVarint(bytes, length, &position, &encodedLength) ||
                encodedLength > length - position) return 0;
            valueOffset = position;
            valueLength = (size_t)encodedLength;
            position += valueLength;
        }
        if (number == 1) {
            if (wire != 2 || parsed.sessionLength || !valueLength) return 0;
            parsed.sessionOffset = valueOffset; parsed.sessionLength = valueLength;
        } else if (number == 2) {
            if (wire != 2 || parsed.contextLength || !valueLength) return 0;
            parsed.contextOffset = valueOffset; parsed.contextLength = valueLength;
            parsed.contextFieldOffset = fieldOffset;
        }
    }
    if (!parsed.contextLength) return 0;
    *result = parsed;
    return 1;
}

// Inspection accepts an omitted session only for diagnostics. Writes still require it.
static int SGAutoDJUpdateContextParse(const uint8_t *bytes, size_t length,
                                      SGAutoDJUpdateContextWire *result) {
    SGAutoDJUpdateContextWire w={0};
    if (!result || !SGAutoDJInspectUpdateContext(bytes,length,&w) || !w.sessionLength) return 0;
    *result=w;
    return 1;
}

static int SGAutoDJUpdateContextSessionMatches(const uint8_t *request,
                                               const SGAutoDJUpdateContextWire *wire,
                                               const uint8_t *session,
                                               size_t sessionLength) {
    if (!request || !wire || !session || !sessionLength ||
        wire->sessionLength != sessionLength) return 0;
    for (size_t i = 0; i < sessionLength; ++i)
        if (request[wire->sessionOffset + i] != session[i]) return 0;
    return 1;
}

// Only for a locally created playback refresh. Preserve every original field.
static inline size_t SGAutoDJBindPlaybackContext(const uint8_t *input,size_t n,
    const uint8_t *playback,size_t count,uint8_t *output,size_t capacity) {
    SGAutoDJUpdateContextWire before={0},after={0};
    if (!output || !playback || !count || count>4096 ||
        !SGAutoDJInspectUpdateContext(input,n,&before) || before.sessionLength) return 0;
    size_t size=n+2+count+(count>=128);
    if (size>capacity || size>1024u*1024u) return 0;
    for (size_t i=0;i<n;i++) output[i]=input[i];
    size_t pos=n;
    output[pos++]=10;
    if(count>=128) output[pos++]=(uint8_t)((count&127)|128);
    output[pos++]=(uint8_t)(count>=128?count>>7:count);
    for(size_t i=0;i<count;i++) output[pos++]=playback[i];
    if (!SGAutoDJUpdateContextParse(output,pos,&after) ||
        !SGAutoDJUpdateContextSessionMatches(output,&after,playback,count) ||
        before.contextOffset!=after.contextOffset || before.contextLength!=after.contextLength) return 0;
    return pos;
}
#endif
