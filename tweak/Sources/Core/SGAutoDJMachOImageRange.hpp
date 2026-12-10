#pragma once
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <limits>

namespace sg_autodj_macho_range {
// The pinned Spotify executable has a non-readable __PAGEZERO segment before
// __TEXT. Skip only that canonical guard segment; malformed other low segments
// remain a hard failure in the caller.
inline bool isPageZero(uint64_t vmaddr,const char *name,uint32_t initprot) noexcept {
    return vmaddr==0&&name&&std::strncmp(name,"__PAGEZERO",16)==0&&initprot==0;
}

inline bool contains(uintptr_t imageBase,uintptr_t preferredBase,uint64_t vmaddr,uint64_t vmsize,
                     uint32_t initprot,uintptr_t address,size_t length,bool executable) noexcept {
    constexpr uint32_t read=1,execute=4;
    if(!length||address>std::numeric_limits<uintptr_t>::max()-length||vmaddr<preferredBase||
       !(initprot&read)||(executable&&!(initprot&execute)))return false;
    const uint64_t delta=vmaddr-preferredBase;
    if(delta>std::numeric_limits<uintptr_t>::max()-imageBase)return false;
    const uintptr_t begin=imageBase+static_cast<uintptr_t>(delta);
    if(vmsize>std::numeric_limits<uintptr_t>::max()-begin||address<begin)return false;
    const uintptr_t offset=address-begin;
    return offset<vmsize&&length<=vmsize-offset;
}
}
