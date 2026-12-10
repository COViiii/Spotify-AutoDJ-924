#pragma once
#include <cstdint>
#include <type_traits>

namespace sg_parent_context_cleanup_abi {
// The shipped ContextSession +0x30 method returns a large native result by
// indirect storage (AAPCS64 x8). Its semantic fields are intentionally opaque.
struct alignas(16) OpaqueResult { uint8_t bytes[0xC0]; };
static_assert(sizeof(OpaqueResult)==0xC0 && alignof(OpaqueResult)==16,"native result storage bounds");
static_assert(std::is_trivial<OpaqueResult>::value,"do not synthesize native result construction/destruction");
using ContextUpdate = OpaqueResult (*)(void *session,const void *context,const void *options);
using ResultDestroy = void (*)(void *result);
} // namespace sg_parent_context_cleanup_abi
