#pragma once
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>

namespace sg_autodj_profile {

enum class Kind : uint8_t {
    Unknown = 0,
    Spotify9190 = 1,
    Spotify924 = 2,
};

constexpr uint8_t kUUID9190[16] = {
    0xFB, 0xCE, 0x22, 0xC1, 0x7E, 0x1B, 0x3E, 0x0D,
    0x9B, 0xE8, 0x66, 0xFF, 0x92, 0x91, 0x94, 0x3E,
};

constexpr uint8_t kUUID924[16] = {
    0xD7, 0xA6, 0xA3, 0xAE, 0x1B, 0x3A, 0x3F, 0x7C,
    0x9F, 0x90, 0x29, 0xD3, 0x93, 0x40, 0xD2, 0x8E,
};

inline Kind kindForUUID(const uint8_t uuid[16]) noexcept {
    if (!uuid) return Kind::Unknown;
    if (!std::memcmp(uuid, kUUID9190, 16)) return Kind::Spotify9190;
    if (!std::memcmp(uuid, kUUID924, 16)) return Kind::Spotify924;
    return Kind::Unknown;
}

inline Kind kindForHeader(const mach_header_64 *h) noexcept {
    if (!h || h->magic != MH_MAGIC_64 || h->ncmds > 4096 || h->sizeofcmds > 1024 * 1024)
        return Kind::Unknown;
    const uint8_t *p = reinterpret_cast<const uint8_t *>(h + 1);
    size_t rem = h->sizeofcmds;
    for (uint32_t i = 0; i < h->ncmds; ++i) {
        if (rem < sizeof(load_command)) return Kind::Unknown;
        const auto *c = reinterpret_cast<const load_command *>(p);
        if (c->cmdsize < sizeof(load_command) || c->cmdsize > rem) return Kind::Unknown;
        if (c->cmd == LC_UUID) {
            if (c->cmdsize < sizeof(uuid_command)) return Kind::Unknown;
            return kindForUUID(reinterpret_cast<const uuid_command *>(p)->uuid);
        }
        p += c->cmdsize;
        rem -= c->cmdsize;
    }
    return Kind::Unknown;
}

inline Kind processImageKind() noexcept {
    static const Kind cached = kindForHeader(
        reinterpret_cast<const mach_header_64 *>(_dyld_get_image_header(0)));
    return cached;
}

inline bool isProcessSpotify924() noexcept {
    return processImageKind() == Kind::Spotify924;
}

struct SessionLayout {
    size_t sessionIDOffset;       // 0x1688 (9.1.90) vs 0x1750 (9.2.4)
    size_t contextOffset;         // 0x1088 (9.1.90) vs 0x1150 (9.2.4)
    size_t currentSourceOffset;   // 0x4D8  (both: state + 0x4C0)
    size_t currentPresentInState; // 0x930  (9.1.90) vs 0x9B8 (9.2.4)
    size_t currentPresentOffset;  // 0x948  (9.1.90) vs 0x9D0 (9.2.4)
    size_t forwardDequeInState;   // 0xDE8  (9.1.90) vs 0xEB0 (9.2.4)
    size_t sourceStride;          // 0x470  (9.1.90) vs 0x4F8 (9.2.4)
    size_t publisherOffset;       // 0x2580 (9.1.90) vs 0x2840 (9.2.4)
};

inline SessionLayout sessionLayout(bool is924) noexcept {
    if (is924) {
        return {0x1750, 0x1150, 0x4D8, 0x9B8, 0x9D0, 0xEB0, 0x4F8, 0x2840};
    }
    return {0x1688, 0x1088, 0x4D8, 0x930, 0x948, 0xDE8, 0x470, 0x2580};
}

inline SessionLayout processSessionLayout() noexcept {
    return sessionLayout(isProcessSpotify924());
}

} // namespace sg_autodj_profile
