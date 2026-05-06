// =============================================================================
// Metal Shim Implementation - Objective-C with C ABI
// =============================================================================
// Wraps Metal Framework for Mojo FFI consumption.
// Build: clang -framework Metal -framework Foundation -shared -o libmetal_shim.dylib
// =============================================================================

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include "metal_shim.h"
#include <string.h>

static id<MTLDevice> metal_create_device(void) {
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (device) return device;

    NSArray<id<MTLDevice>>* devices = MTLCopyAllDevices();
    if (devices && [devices count] > 0) {
        return [[devices objectAtIndex:0] retain];
    }
    return nil;
}

// ---------------------------------------------------------------------------
// Internal context structure
// ---------------------------------------------------------------------------

typedef struct {
    id<MTLDevice>               device;
    id<MTLCommandQueue>         queue;
    id<MTLComputePipelineState> pipeline_seeds;
    id<MTLComputePipelineState> pipeline_grind;
    char                        device_name[256];
} MetalContextImpl;

// Internal flight structure for double-buffered dispatch
// Under MRC: objects are explicitly retained on store, released on wait.
typedef struct {
    id<MTLCommandBuffer>    command_buffer;
    id<MTLBuffer>           seed_buffer;
    id<MTLBuffer>           hit_count_buffer;
    uint32_t                max_seeds;
    uint32_t                bytes_per_match;  // 32 for seeds, 64 for grind matches
} MetalFlightImpl;

// ---------------------------------------------------------------------------
// Query
// ---------------------------------------------------------------------------

int metal_is_available(void) {
    @autoreleasepool {
        id<MTLDevice> device = metal_create_device();
        return device != nil ? 1 : 0;
    }
}

// ---------------------------------------------------------------------------
// Lifecycle
// ---------------------------------------------------------------------------

MetalContext metal_init(const char* kernel_source_path) {
    @autoreleasepool {
        id<MTLDevice> device = metal_create_device();
        if (!device) {
            fprintf(stderr, "[metal_shim] No Metal device available\n");
            return NULL;
        }

        NSError* error = nil;

        NSString* path = [NSString stringWithUTF8String:kernel_source_path];
        id<MTLLibrary> library = nil;

        // Try loading pre-compiled .metallib first (much faster, avoids XPC timeout)
        NSString* metallib_path = [[path stringByDeletingPathExtension]
                                    stringByAppendingPathExtension:@"metallib"];
        NSURL* metallib_url = [NSURL fileURLWithPath:metallib_path];
        library = [device newLibraryWithURL:metallib_url error:&error];

        if (!library) {
            // Fall back to runtime compilation from source
            error = nil;
            NSString* source = [NSString stringWithContentsOfFile:path
                                                         encoding:NSUTF8StringEncoding
                                                            error:&error];
            if (!source) {
                fprintf(stderr, "[metal_shim] Failed to load kernel source '%s': %s\n",
                        kernel_source_path,
                        [[error localizedDescription] UTF8String]);
                return NULL;
            }

            MTLCompileOptions* options = [[MTLCompileOptions alloc] init];
            options.fastMathEnabled = YES;

            library = [device newLibraryWithSource:source
                                           options:options
                                             error:&error];
            if (!library) {
                fprintf(stderr, "[metal_shim] Kernel compilation failed: %s\n",
                        [[error localizedDescription] UTF8String]);
                return NULL;
            }
        }

        // Create pipeline for generate_seeds
        id<MTLFunction> seeds_fn = [library newFunctionWithName:@"generate_seeds"];
        if (!seeds_fn) {
            fprintf(stderr, "[metal_shim] Function 'generate_seeds' not found\n");
            return NULL;
        }
        id<MTLComputePipelineState> pipeline_seeds =
            [device newComputePipelineStateWithFunction:seeds_fn error:&error];
        if (!pipeline_seeds) {
            fprintf(stderr, "[metal_shim] Pipeline (generate_seeds) failed: %s\n",
                    [[error localizedDescription] UTF8String]);
            return NULL;
        }

        // Create pipeline for vanity_grind
        id<MTLFunction> grind_fn = [library newFunctionWithName:@"vanity_grind"];
        id<MTLComputePipelineState> pipeline_grind = nil;
        if (grind_fn) {
            pipeline_grind = [device newComputePipelineStateWithFunction:grind_fn error:&error];
            if (!pipeline_grind) {
                fprintf(stderr, "[metal_shim] Pipeline (vanity_grind) failed: %s\n",
                        [[error localizedDescription] UTF8String]);
                // Non-fatal: continue without GPU grind support
            }
        }

        id<MTLCommandQueue> queue = [device newCommandQueue];
        if (!queue) {
            fprintf(stderr, "[metal_shim] Failed to create command queue\n");
            return NULL;
        }

        MetalContextImpl* ctx = (MetalContextImpl*)calloc(1, sizeof(MetalContextImpl));
        if (!ctx) return NULL;

        ctx->device          = device;
        ctx->queue           = queue;
        ctx->pipeline_seeds  = pipeline_seeds;
        ctx->pipeline_grind  = pipeline_grind;

        const char* name = [[device name] UTF8String];
        strncpy(ctx->device_name, name ? name : "Unknown Metal Device", sizeof(ctx->device_name) - 1);

        return (MetalContext)ctx;
    }
}

void metal_destroy(MetalContext ctx) {
    if (ctx) {
        free(ctx);
    }
}

// ---------------------------------------------------------------------------
// Query (continued)
// ---------------------------------------------------------------------------

uint32_t metal_recommended_threadgroup_size(MetalContext ctx) {
    MetalContextImpl* impl = (MetalContextImpl*)ctx;
    if (!impl) return 256;

    NSUInteger max_threads = [impl->pipeline_seeds maxTotalThreadsPerThreadgroup];
    if (max_threads >= 256) return 256;
    if (max_threads >= 128) return 128;
    return (uint32_t)max_threads;
}

const char* metal_device_name(MetalContext ctx) {
    MetalContextImpl* impl = (MetalContextImpl*)ctx;
    if (!impl) return "N/A";
    return impl->device_name;
}

// ---------------------------------------------------------------------------
// Synchronous dispatch: generate_seeds
// ---------------------------------------------------------------------------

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
) {
    @autoreleasepool {
        MetalContextImpl* impl = (MetalContextImpl*)ctx;
        if (!impl) return 0;
        uint32_t key_lo32 = (uint32_t)key_lo;
        uint32_t key_hi32 = (uint32_t)key_hi;
        uint32_t counter_lo32 = (uint32_t)counter_lo;
        uint32_t counter_hi32 = (uint32_t)counter_hi;
        uint32_t seeds_per_thread32 = (uint32_t)seeds_per_thread;
        uint32_t max_seeds32 = (uint32_t)max_seeds;
        uint32_t num_threads32 = (uint32_t)num_threads;
        uint32_t threadgroup_size32 = (uint32_t)threadgroup_size;

        uint32_t params[6] = {
            key_lo32, key_hi32, counter_lo32, counter_hi32, seeds_per_thread32, max_seeds32
        };

        uint32_t seed_buffer_size = max_seeds32 * 32;

        id<MTLBuffer> seedBuffer = [impl->device
            newBufferWithLength:seed_buffer_size
                       options:MTLResourceStorageModeShared];

        uint32_t zero = 0;
        id<MTLBuffer> hitCountBuffer = [impl->device
            newBufferWithBytes:&zero
                       length:sizeof(uint32_t)
                      options:MTLResourceStorageModeShared];

        id<MTLBuffer> paramsBuffer = [impl->device
            newBufferWithBytes:params
                       length:6 * sizeof(uint32_t)
                      options:MTLResourceStorageModeShared];

        if (!seedBuffer || !hitCountBuffer || !paramsBuffer) {
            fprintf(stderr, "[metal_shim] Buffer allocation failed\n");
            return 0;
        }

        id<MTLCommandBuffer> commandBuffer = [impl->queue commandBuffer];
        id<MTLComputeCommandEncoder> encoder = [commandBuffer computeCommandEncoder];

        [encoder setComputePipelineState:impl->pipeline_seeds];
        [encoder setBuffer:seedBuffer     offset:0 atIndex:0];
        [encoder setBuffer:hitCountBuffer offset:0 atIndex:1];
        [encoder setBuffer:paramsBuffer   offset:0 atIndex:2];

        MTLSize gridSize  = MTLSizeMake(num_threads32, 1, 1);
        MTLSize groupSize = MTLSizeMake(threadgroup_size32, 1, 1);

        [encoder dispatchThreads:gridSize threadsPerThreadgroup:groupSize];
        [encoder endEncoding];

        [commandBuffer commit];
        [commandBuffer waitUntilCompleted];

        if ([commandBuffer error]) {
            fprintf(stderr, "[metal_shim] GPU execution error: %s\n",
                    [[[commandBuffer error] localizedDescription] UTF8String]);
            return 0;
        }

        uint32_t hit_count = *(uint32_t*)[hitCountBuffer contents];
        if (hit_count > max_seeds32) hit_count = max_seeds32;

        memcpy(output_seeds, [seedBuffer contents], hit_count * 32);

        return hit_count;
    }
}

// ---------------------------------------------------------------------------
// Synchronous dispatch: vanity_grind
// ---------------------------------------------------------------------------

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
) {
    @autoreleasepool {
        MetalContextImpl* impl = (MetalContextImpl*)ctx;
        if (!impl || !impl->pipeline_grind) return 0;
        uint32_t key_lo32 = (uint32_t)key_lo;
        uint32_t key_hi32 = (uint32_t)key_hi;
        uint32_t counter_lo32 = (uint32_t)counter_lo;
        uint32_t counter_hi32 = (uint32_t)counter_hi;
        uint32_t seeds_per_thread32 = (uint32_t)seeds_per_thread;
        uint32_t max_matches32 = (uint32_t)max_matches;
        uint32_t prefix_len32 = (uint32_t)prefix_len;
        uint32_t suffix_len32 = (uint32_t)suffix_len;
        uint32_t num_threads32 = (uint32_t)num_threads;
        uint32_t threadgroup_size32 = (uint32_t)threadgroup_size;

        uint32_t params[6] = {
            key_lo32, key_hi32, counter_lo32, counter_hi32, seeds_per_thread32, max_matches32
        };
        uint32_t seed_buffer_size = max_matches32 * 64;  // 64 bytes per match (seed + pubkey)

        id<MTLBuffer> seedBuffer = [impl->device
            newBufferWithLength:seed_buffer_size
                       options:MTLResourceStorageModeShared];

        uint32_t zero = 0;
        id<MTLBuffer> matchCountBuffer = [impl->device
            newBufferWithBytes:&zero
                       length:sizeof(uint32_t)
                      options:MTLResourceStorageModeShared];

        id<MTLBuffer> paramsBuffer = [impl->device
            newBufferWithBytes:params
                       length:6 * sizeof(uint32_t)
                      options:MTLResourceStorageModeShared];

        // Prefix string buffer (at least 1 byte even if empty)
        uint32_t prefix_buf_len = prefix_len32 > 0 ? prefix_len32 : 1;

        id<MTLBuffer> prefixBuffer = [impl->device
            newBufferWithBytes:(prefix_len32 > 0 ? prefix : (const uint8_t*)"\0")
                       length:prefix_buf_len
                      options:MTLResourceStorageModeShared];

        uint32_t match_meta[2] = { prefix_len32, suffix_len32 };
        id<MTLBuffer> prefixMetaBuffer = [impl->device
            newBufferWithBytes:match_meta
                       length:2 * sizeof(uint32_t)
                      options:MTLResourceStorageModeShared];

        uint32_t suffix_buf_len = suffix_len32 > 0 ? suffix_len32 : 1;
        id<MTLBuffer> suffixBuffer = [impl->device
            newBufferWithBytes:(suffix_len32 > 0 ? suffix : (const uint8_t*)"\0")
                       length:suffix_buf_len
                      options:MTLResourceStorageModeShared];

        if (!seedBuffer || !matchCountBuffer || !paramsBuffer || !prefixBuffer || !prefixMetaBuffer || !suffixBuffer) {
            fprintf(stderr, "[metal_shim] Buffer allocation failed (vanity_grind)\n");
            return 0;
        }

        id<MTLCommandBuffer> commandBuffer = [impl->queue commandBuffer];
        id<MTLComputeCommandEncoder> encoder = [commandBuffer computeCommandEncoder];

        [encoder setComputePipelineState:impl->pipeline_grind];
        [encoder setBuffer:seedBuffer        offset:0 atIndex:0];
        [encoder setBuffer:matchCountBuffer  offset:0 atIndex:1];
        [encoder setBuffer:paramsBuffer      offset:0 atIndex:2];
        [encoder setBuffer:prefixBuffer      offset:0 atIndex:3];
        [encoder setBuffer:prefixMetaBuffer  offset:0 atIndex:4];
        [encoder setBuffer:suffixBuffer      offset:0 atIndex:5];

        // Use smaller threadgroup for grind (high register pressure)
        uint32_t grind_tg = threadgroup_size32;
        NSUInteger max_tg = [impl->pipeline_grind maxTotalThreadsPerThreadgroup];
        if (grind_tg > (uint32_t)max_tg) grind_tg = (uint32_t)max_tg;

        MTLSize gridSize  = MTLSizeMake(num_threads32, 1, 1);
        MTLSize groupSize = MTLSizeMake(grind_tg, 1, 1);

        [encoder dispatchThreads:gridSize threadsPerThreadgroup:groupSize];
        [encoder endEncoding];

        [commandBuffer commit];
        [commandBuffer waitUntilCompleted];

        if ([commandBuffer error]) {
            fprintf(stderr, "[metal_shim] GPU execution error (vanity_grind): %s\n",
                    [[[commandBuffer error] localizedDescription] UTF8String]);
            return 0;
        }

        uint32_t match_count = *(uint32_t*)[matchCountBuffer contents];
        if (match_count > max_matches32) match_count = max_matches32;

        memcpy(output_seeds, [seedBuffer contents], match_count * 64);

        return match_count;
    }
}

// ---------------------------------------------------------------------------
// Async dispatch: vanity_grind (for GPU+CPU concurrent execution)
// ---------------------------------------------------------------------------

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
) {
    @autoreleasepool {
        MetalContextImpl* impl = (MetalContextImpl*)ctx;
        if (!impl || !impl->pipeline_grind) return NULL;
        uint32_t key_lo32 = (uint32_t)key_lo;
        uint32_t key_hi32 = (uint32_t)key_hi;
        uint32_t counter_lo32 = (uint32_t)counter_lo;
        uint32_t counter_hi32 = (uint32_t)counter_hi;
        uint32_t seeds_per_thread32 = (uint32_t)seeds_per_thread;
        uint32_t max_matches32 = (uint32_t)max_matches;
        uint32_t prefix_len32 = (uint32_t)prefix_len;
        uint32_t suffix_len32 = (uint32_t)suffix_len;
        uint32_t num_threads32 = (uint32_t)num_threads;
        uint32_t threadgroup_size32 = (uint32_t)threadgroup_size;
        uint32_t params[6] = {
            key_lo32, key_hi32, counter_lo32, counter_hi32, seeds_per_thread32, max_matches32
        };
        uint32_t seed_buffer_size = max_matches32 * 64;

        id<MTLBuffer> seedBuffer = [impl->device
            newBufferWithLength:seed_buffer_size
                       options:MTLResourceStorageModeShared];

        uint32_t zero = 0;
        id<MTLBuffer> matchCountBuffer = [impl->device
            newBufferWithBytes:&zero
                       length:sizeof(uint32_t)
                      options:MTLResourceStorageModeShared];

        id<MTLBuffer> paramsBuffer = [impl->device
            newBufferWithBytes:params
                       length:6 * sizeof(uint32_t)
                      options:MTLResourceStorageModeShared];

        uint32_t prefix_buf_len = prefix_len32 > 0 ? prefix_len32 : 1;
        id<MTLBuffer> prefixBuffer = [impl->device
            newBufferWithBytes:(prefix_len32 > 0 ? prefix : (const uint8_t*)"\0")
                       length:prefix_buf_len
                      options:MTLResourceStorageModeShared];

        uint32_t match_meta[2] = { prefix_len32, suffix_len32 };
        id<MTLBuffer> prefixMetaBuffer = [impl->device
            newBufferWithBytes:match_meta
                       length:2 * sizeof(uint32_t)
                      options:MTLResourceStorageModeShared];

        uint32_t suffix_buf_len = suffix_len32 > 0 ? suffix_len32 : 1;
        id<MTLBuffer> suffixBuffer = [impl->device
            newBufferWithBytes:(suffix_len32 > 0 ? suffix : (const uint8_t*)"\0")
                       length:suffix_buf_len
                      options:MTLResourceStorageModeShared];

        if (!seedBuffer || !matchCountBuffer || !paramsBuffer || !prefixBuffer || !prefixMetaBuffer || !suffixBuffer)
            return NULL;

        id<MTLCommandBuffer> commandBuffer = [impl->queue commandBuffer];
        id<MTLComputeCommandEncoder> encoder = [commandBuffer computeCommandEncoder];

        [encoder setComputePipelineState:impl->pipeline_grind];
        [encoder setBuffer:seedBuffer        offset:0 atIndex:0];
        [encoder setBuffer:matchCountBuffer  offset:0 atIndex:1];
        [encoder setBuffer:paramsBuffer      offset:0 atIndex:2];
        [encoder setBuffer:prefixBuffer      offset:0 atIndex:3];
        [encoder setBuffer:prefixMetaBuffer  offset:0 atIndex:4];
        [encoder setBuffer:suffixBuffer      offset:0 atIndex:5];

        uint32_t grind_tg = threadgroup_size32;
        NSUInteger max_tg = [impl->pipeline_grind maxTotalThreadsPerThreadgroup];
        if (grind_tg > (uint32_t)max_tg) grind_tg = (uint32_t)max_tg;

        [encoder dispatchThreads:MTLSizeMake(num_threads32, 1, 1)
              threadsPerThreadgroup:MTLSizeMake(grind_tg, 1, 1)];
        [encoder endEncoding];
        [commandBuffer commit];  // non-blocking

        MetalFlightImpl* flight = (MetalFlightImpl*)calloc(1, sizeof(MetalFlightImpl));
        if (!flight) return NULL;

        // Retain objects so they survive the @autoreleasepool drain
        flight->command_buffer   = [commandBuffer retain];
        flight->seed_buffer      = [seedBuffer retain];
        flight->hit_count_buffer = [matchCountBuffer retain];
        flight->max_seeds        = max_matches32;
        flight->bytes_per_match  = 64;

        return (MetalFlight)flight;
    }
}

uint32_t metal_vanity_grind_wait(
    MetalFlight flight,
    uint8_t*    output_seeds,
    uint32_t    max_matches
) {
    @autoreleasepool {
        MetalFlightImpl* f = (MetalFlightImpl*)flight;
        if (!f) return 0;

        [f->command_buffer waitUntilCompleted];

        if ([f->command_buffer error]) {
            fprintf(stderr, "[metal_shim] Async grind error: %s\n",
                    [[[f->command_buffer error] localizedDescription] UTF8String]);
            [f->command_buffer release];
            [f->seed_buffer release];
            [f->hit_count_buffer release];
            free(f);
            return 0;
        }

        uint32_t match_count = *(uint32_t*)[f->hit_count_buffer contents];
        if (match_count > max_matches) match_count = max_matches;

        memcpy(output_seeds, [f->seed_buffer contents], match_count * 64);

        [f->command_buffer release];
        [f->seed_buffer release];
        [f->hit_count_buffer release];
        free(f);
        return match_count;
    }
}

// ---------------------------------------------------------------------------
// Async dispatch for double-buffering (seed generation)
// ---------------------------------------------------------------------------

MetalFlight metal_dispatch_async(
    MetalContext        ctx,
    const uint32_t      params[6],
    uint32_t            num_threads,
    uint32_t            threadgroup_size
) {
    @autoreleasepool {
        MetalContextImpl* impl = (MetalContextImpl*)ctx;
        if (!impl) return NULL;

        uint32_t max_seeds = params[5];
        uint32_t seed_buffer_size = max_seeds * 32;

        id<MTLBuffer> seedBuffer = [impl->device
            newBufferWithLength:seed_buffer_size
                       options:MTLResourceStorageModeShared];

        uint32_t zero = 0;
        id<MTLBuffer> hitCountBuffer = [impl->device
            newBufferWithBytes:&zero
                       length:sizeof(uint32_t)
                      options:MTLResourceStorageModeShared];

        id<MTLBuffer> paramsBuffer = [impl->device
            newBufferWithBytes:params
                       length:6 * sizeof(uint32_t)
                      options:MTLResourceStorageModeShared];

        if (!seedBuffer || !hitCountBuffer || !paramsBuffer) return NULL;

        id<MTLCommandBuffer> commandBuffer = [impl->queue commandBuffer];
        id<MTLComputeCommandEncoder> encoder = [commandBuffer computeCommandEncoder];

        [encoder setComputePipelineState:impl->pipeline_seeds];
        [encoder setBuffer:seedBuffer     offset:0 atIndex:0];
        [encoder setBuffer:hitCountBuffer offset:0 atIndex:1];
        [encoder setBuffer:paramsBuffer   offset:0 atIndex:2];

        MTLSize gridSize  = MTLSizeMake(num_threads, 1, 1);
        MTLSize groupSize = MTLSizeMake(threadgroup_size, 1, 1);

        [encoder dispatchThreads:gridSize threadsPerThreadgroup:groupSize];
        [encoder endEncoding];

        [commandBuffer commit];

        MetalFlightImpl* flight = (MetalFlightImpl*)calloc(1, sizeof(MetalFlightImpl));
        if (!flight) return NULL;

        // Retain objects so they survive the @autoreleasepool drain
        flight->command_buffer   = [commandBuffer retain];
        flight->seed_buffer      = [seedBuffer retain];
        flight->hit_count_buffer = [hitCountBuffer retain];
        flight->max_seeds        = max_seeds;
        flight->bytes_per_match  = 32;

        return (MetalFlight)flight;
    }
}

uint32_t metal_flight_wait(
    MetalFlight flight,
    uint8_t*    output_seeds,
    uint32_t    max_seeds
) {
    @autoreleasepool {
        MetalFlightImpl* f = (MetalFlightImpl*)flight;
        if (!f) return 0;

        [f->command_buffer waitUntilCompleted];

        if ([f->command_buffer error]) {
            fprintf(stderr, "[metal_shim] Async GPU error: %s\n",
                    [[[f->command_buffer error] localizedDescription] UTF8String]);
            [f->command_buffer release];
            [f->seed_buffer release];
            [f->hit_count_buffer release];
            free(f);
            return 0;
        }

        uint32_t hit_count = *(uint32_t*)[f->hit_count_buffer contents];
        uint32_t to_copy = hit_count < max_seeds ? hit_count : max_seeds;

        memcpy(output_seeds, [f->seed_buffer contents], to_copy * 32);

        [f->command_buffer release];
        [f->seed_buffer release];
        [f->hit_count_buffer release];
        free(f);
        return to_copy;
    }
}
