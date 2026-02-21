# =============================================================================
# Test: CPU Philox seed generation matches GPU kernel Philox
# =============================================================================
#
# GPU kernels append seeds via atomic writes, so output ordering is not stable.
# This test compares batches as an unordered set of seeds.
# =============================================================================

from vanity.gpu_dispatch import MetalGPU
from vanity.prng import generate_seed


fn _run_batch(
    gpu: MetalGPU, master_key: UInt64, start_counter: UInt64, threads: UInt32
) -> Int:
    var failed = 0
    var batch_size = threads

    var gpu_result = gpu.generate_seeds(
        master_key,
        start_counter,
        threads,
        UInt32(1),
        batch_size,
    )

    if gpu_result.num_seeds != batch_size:
        print(
            "  FAIL start=" + String(start_counter)
            + ": expected " + String(Int(batch_size))
            + " seeds, got " + String(Int(gpu_result.num_seeds))
        )
        return 1

    var cpu_seeds = List[List[UInt8]](capacity=Int(batch_size))
    for i in range(Int(batch_size)):
        cpu_seeds.append(generate_seed(master_key, start_counter + UInt64(i)))

    var used = List[Bool](capacity=Int(batch_size))
    for _ in range(Int(batch_size)):
        used.append(False)

    for gi in range(Int(batch_size)):
        var found = False
        for ci in range(Int(batch_size)):
            if used[ci]:
                continue
            var same = True
            for k in range(32):
                if gpu_result.seed_buffer[gi * 32 + k] != cpu_seeds[ci][k]:
                    same = False
                    break
            if same:
                used[ci] = True
                found = True
                break
        if not found:
            failed += 1

    # Ensure all CPU seeds were matched exactly once.
    for i in range(Int(batch_size)):
        if not used[i]:
            failed += 1

    return failed


fn main() raises:
    print("=== Philox CPU/GPU Consistency Test ===")

    var gpu = MetalGPU("./kernels/vanity.metal")
    if not gpu.is_available():
        print("SKIP: Metal GPU not available")
        return

    var master_key: UInt64 = UInt64(0xDEADBEEFCAFE1234)
    var threads = gpu.threadgroup_size()
    if threads == UInt32(0):
        threads = UInt32(64)

    var failed = 0
    failed += _run_batch(gpu, master_key, UInt64(0), threads)
    failed += _run_batch(gpu, master_key, UInt64(12345), threads)
    failed += _run_batch(gpu, master_key, UInt64(987654321), threads)

    gpu.destroy()

    if failed == 0:
        print("  PASS")
        return

    raise Error("test_philox_consistency failed: " + String(failed) + " mismatched checks")
