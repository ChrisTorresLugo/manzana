// =============================================================================
// Metal Shim - C ABI interface for Mojo FFI
// =============================================================================
// Minimal Objective-C wrapper exposing Metal compute dispatch to Mojo.
// This is the ONLY non-Mojo component besides the .metal kernel.
// =============================================================================

#ifndef METAL_SHIM_H
#define METAL_SHIM_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Opaque handle for the Metal compute context
typedef void* MetalContext;

// ---------------------------------------------------------------------------
// Lifecycle
// ---------------------------------------------------------------------------

// Initialize Metal: create device, compile kernel from source file, create queue.
// Returns NULL if Metal is not available or kernel compilation fails.
MetalContext metal_init(const char* kernel_source_path);

// Release all Metal resources.
void metal_destroy(MetalContext ctx);

// ---------------------------------------------------------------------------
// Query
// ---------------------------------------------------------------------------

// Returns 1 if a Metal GPU device is available, 0 otherwise.
int metal_is_available(void);

// Recommended threadgroup size for the current device/pipeline.
uint32_t metal_recommended_threadgroup_size(MetalContext ctx);

// Device name string (valid for lifetime of ctx).
const char* metal_device_name(MetalContext ctx);

// ---------------------------------------------------------------------------
// Dispatch: generate_seeds (Phase 1 kernel)
// ---------------------------------------------------------------------------

// Generate seeds on GPU using the generate_seeds kernel.
//
// output_seeds: caller-allocated buffer of at least max_seeds * 32 bytes.
// Returns: actual number of seeds written.
uint32_t metal_generate_seeds(
    MetalContext        ctx,
    uint64_t            key_lo,
    uint64_t            key_hi,
    uint64_t            counter_lo,
    uint64_t            counter_hi,
    uint64_t            seeds_per_thread,
    uint64_t            max_seeds,
    uint8_t*            output_seeds,
    uint64_t            num_threads,
    uint64_t            threadgroup_size
);

// ---------------------------------------------------------------------------
// Dispatch: vanity_grind (Phase 2 kernel - full GPU pipeline)
// ---------------------------------------------------------------------------

// Run full Ed25519 vanity key search on GPU.
//
// prefix: base58 prefix bytes to match
// prefix_len: length of prefix
// output_seeds: buffer for matching entries (seed + pubkey, max_matches * 64 bytes)
// Returns: number of matching seeds found
uint32_t metal_vanity_grind(
    MetalContext        ctx,
    uint64_t            key_lo,
    uint64_t            key_hi,
    uint64_t            counter_lo,
    uint64_t            counter_hi,
    uint64_t            seeds_per_thread,
    uint64_t            max_matches,
    const uint8_t*      prefix,
    uint64_t            prefix_len,
    const uint8_t*      suffix,
    uint64_t            suffix_len,
    uint8_t*            output_seeds,
    uint64_t            num_threads,
    uint64_t            threadgroup_size
);

// ---------------------------------------------------------------------------
// Double-buffered / async dispatch
// ---------------------------------------------------------------------------

// Opaque handle for an in-flight GPU dispatch
typedef void* MetalFlight;

// Begin async vanity grind. Returns a flight handle.
MetalFlight metal_vanity_grind_async(
    MetalContext        ctx,
    uint64_t            key_lo,
    uint64_t            key_hi,
    uint64_t            counter_lo,
    uint64_t            counter_hi,
    uint64_t            seeds_per_thread,
    uint64_t            max_matches,
    const uint8_t*      prefix,
    uint64_t            prefix_len,
    const uint8_t*      suffix,
    uint64_t            suffix_len,
    uint64_t            num_threads,
    uint64_t            threadgroup_size
);

// Wait for async vanity grind to complete. Copies matches to output.
// Returns number of matches found.
uint32_t metal_vanity_grind_wait(
    MetalFlight         flight,
    uint8_t*            output_seeds,
    uint32_t            max_matches
);

// Begin async seed generation. Returns a flight handle.
MetalFlight metal_dispatch_async(
    MetalContext        ctx,
    const uint32_t      params[6],
    uint32_t            num_threads,
    uint32_t            threadgroup_size
);

// Wait for async dispatch to complete. Copies seeds to output_seeds.
// Returns number of seeds written.
uint32_t metal_flight_wait(
    MetalFlight         flight,
    uint8_t*            output_seeds,
    uint32_t            max_seeds
);

#ifdef __cplusplus
}
#endif

#endif // METAL_SHIM_H
