# =============================================================================
# manzana - Solana Vanity Key Generator
# =============================================================================
# CLI entry point. Metal GPU acceleration on Apple Silicon with CPU fallback.
# =============================================================================

from sys import argv
from time import perf_counter_ns

from vanity.base58 import encode_base58
from vanity.ed25519 import derive_keypair
from vanity.gpu_dispatch import MetalGPU
from vanity.cpu_worker import (
    MatchCriteria, VanityMatch, process_seeds_from_buffer,
)
from vanity.checkpoint import Checkpoint, checkpoint_save, checkpoint_load
from vanity.output import write_keypair
from vanity.threading import parallel_search, get_num_workers


# ---------------------------------------------------------------------------
# CLI argument parsing
# ---------------------------------------------------------------------------
@fieldwise_init
struct CLIArgs(ImplicitlyCopyable):
    var use_gpu: Bool
    var prefix: String
    var contains: String
    var suffix: String
    var count: Int
    var batch_size: Int
    var max_seconds: Int
    var output_path: String
    var checkpoint_path: String
    var bench_mode: Bool
    var kernel_path: String
    var num_threads: Int
    var show_help: Bool


fn parse_args() -> CLIArgs:
    """Parse command-line arguments."""
    var args = argv()
    var use_gpu = True
    var prefix = String("")
    var contains = String("")
    var suffix = String("")
    var count = 1
    var batch_size = 0
    var max_seconds = 0
    var output_path = String("./vanity-keypair.json")
    var checkpoint_path = String("")
    var bench_mode = False
    var kernel_path = String("./kernels/vanity.metal")
    var num_threads = 0
    var show_help = False

    var i = 1
    while i < len(args):
        var arg = String(args[i])
        if arg == "--gpu":
            use_gpu = True
        elif arg == "--cpu":
            use_gpu = False
        elif arg == "--prefix" and i + 1 < len(args):
            i += 1
            prefix = String(args[i])
        elif arg == "--contains" and i + 1 < len(args):
            i += 1
            contains = String(args[i])
        elif arg == "--suffix" and i + 1 < len(args):
            i += 1
            suffix = String(args[i])
        elif arg == "--count" and i + 1 < len(args):
            i += 1
            count = _parse_int(String(args[i]))
        elif arg == "--batch-size" and i + 1 < len(args):
            i += 1
            batch_size = _parse_int(String(args[i]))
        elif arg == "--max-seconds" and i + 1 < len(args):
            i += 1
            max_seconds = _parse_int(String(args[i]))
        elif arg == "--output" and i + 1 < len(args):
            i += 1
            output_path = String(args[i])
        elif arg == "--checkpoint" and i + 1 < len(args):
            i += 1
            checkpoint_path = String(args[i])
        elif arg == "--kernel" and i + 1 < len(args):
            i += 1
            kernel_path = String(args[i])
        elif arg == "--bench":
            bench_mode = True
        elif arg == "--threads" and i + 1 < len(args):
            i += 1
            num_threads = _parse_int(String(args[i]))
        elif arg == "--help" or arg == "-h":
            _print_usage()
            show_help = True
        i += 1

    return CLIArgs(
        use_gpu, prefix, contains, suffix, count, batch_size,
        max_seconds, output_path, checkpoint_path, bench_mode, kernel_path,
        num_threads, show_help,
    )


fn _parse_int(s: String) -> Int:
    var result = 0
    var bytes = s.as_bytes()
    for i in range(len(bytes)):
        var b = Int(bytes[i])
        if b >= 48 and b <= 57:
            result = result * 10 + (b - 48)
    return result


fn _print_usage():
    print("Usage: manzana [OPTIONS]")
    print("")
    print("Options:")
    print("  --gpu              Use Metal GPU acceleration (default)")
    print("  --cpu              Use CPU-only mode")
    print("  --prefix <str>     Match base58 pubkey prefix")
    print("  --contains <str>   Match base58 pubkey substring")
    print("  --suffix <str>     Match base58 pubkey suffix")
    print("  --count <n>        Number of matches to find (default: 1)")
    print("  --batch-size <n>   Seeds per batch (default: auto)")
    print("  --max-seconds <n>  Maximum search time in seconds")
    print("  --threads <n>      CPU threads (CPU mode: auto, GPU prefix mode: 0/off)")
    print("  --output <path>    Output keypair path (default: ./vanity-keypair.json)")
    print("  --checkpoint <path> Checkpoint file for resume")
    print("  --kernel <path>    Metal kernel source path")
    print("  --bench            Run benchmark mode")
    print("  --help, -h         Show this help")


fn _print_criteria(args: CLIArgs):
    """Print active search criteria."""
    if len(args.prefix) > 0:
        print("  Prefix:   " + args.prefix)
    if len(args.contains) > 0:
        print("  Contains: " + args.contains)
    if len(args.suffix) > 0:
        print("  Suffix:   " + args.suffix)
    print("  Count:    " + String(args.count))


fn _report_progress(
    seeds_checked: UInt64, start_ns: UInt, checkpoint_path: String,
    master_key: UInt64, next_counter: UInt64, matches_found: Int,
) raises:
    """Print progress and optionally save checkpoint."""
    var elapsed = Float64(perf_counter_ns() - start_ns) / 1e9
    var rate = Float64(Int(seeds_checked)) / elapsed
    print("[" + String(Int(elapsed)) + "s] Checked "
          + String(seeds_checked) + " keys ("
          + String(Int(rate)) + " keys/sec)")

    if len(checkpoint_path) > 0:
        var cp = Checkpoint(master_key, next_counter, matches_found, seeds_checked)
        checkpoint_save(checkpoint_path, cp)


fn _print_final(matches_found: Int, seeds_checked: UInt64, start_ns: UInt):
    """Print final search summary."""
    var total_elapsed = Float64(perf_counter_ns() - start_ns) / 1e9
    print("")
    if matches_found > 0:
        print("Found " + String(matches_found) + " match(es) in "
              + String(total_elapsed) + "s (" + String(seeds_checked)
              + " keys checked)")
    else:
        print("No matches found after " + String(seeds_checked)
              + " keys checked (" + String(total_elapsed) + "s)")


fn _handle_match(
    m: VanityMatch, match_num: Int, total: Int, output_path: String,
) raises:
    """Write a match to disk and print info."""
    var out_path = output_path
    if total > 1:
        out_path = output_path + "." + String(match_num)
    write_keypair(out_path, m.keypair)
    print("Match " + String(match_num) + "/" + String(total)
          + ": " + m.pubkey_b58)
    print("  Saved to: " + out_path)


# ---------------------------------------------------------------------------
# Benchmark mode
# ---------------------------------------------------------------------------
fn run_bench(args: CLIArgs) raises:
    """Run benchmark for --bench mode."""
    print("=== Benchmark Mode ===")
    var bench_seconds = 3
    if args.max_seconds > 0:
        bench_seconds = args.max_seconds

    var batch_size = args.batch_size
    if batch_size == 0:
        if args.use_gpu:
            batch_size = 524288
        else:
            batch_size = 10000

    # Impossible match criteria for pure throughput test
    var criteria = MatchCriteria(String("ZZZZZZ"), String(""), String(""))
    var master_key: UInt64 = UInt64(0xDEADBEEFCAFE1234)

    if args.use_gpu:
        try:
            var gpu = MetalGPU(args.kernel_path)
            if gpu.is_available():
                var num_workers = args.num_threads
                var cpu_batch = 0
                if num_workers > 0:
                    cpu_batch = 3584 * num_workers

                print("GPU: " + gpu.device_name())
                if cpu_batch > 0:
                    print("Mode: GPU+CPU concurrent (" + String(num_workers) + " CPU threads)")
                else:
                    print("Mode: GPU-only")

                var num_threads = UInt32(batch_size)
                var max_matches = UInt32(256)
                var start_ns = perf_counter_ns()
                var total_checked: UInt64 = UInt64(0)
                var gpu_counter: UInt64 = UInt64(0)
                var warned_gpu_fallback = False
                var gpu_failed = False

                while True:
                    var elapsed_s = Float64(perf_counter_ns() - start_ns) / 1e9
                    if elapsed_s >= Float64(bench_seconds):
                        break

                    var flight = gpu.vanity_grind_async(
                        master_key, gpu_counter, criteria.prefix,
                        num_threads, max_matches,
                    )
                    var gpu_active = flight != 0
                    if not gpu_active and not warned_gpu_fallback:
                        if cpu_batch > 0:
                            print("Warning: GPU grind pipeline unavailable; benchmark is CPU-only.")
                        else:
                            print("Warning: GPU grind pipeline unavailable; falling back to CPU benchmark.")
                        warned_gpu_fallback = True
                    if not gpu_active and cpu_batch == 0:
                        gpu_failed = True
                        break

                    if cpu_batch > 0:
                        var cpu_counter = gpu_counter
                        if gpu_active:
                            cpu_counter += UInt64(batch_size)
                        _ = parallel_search(
                            master_key, cpu_counter, cpu_batch, criteria, num_workers,
                        )

                    var gpu_checked: UInt64 = UInt64(0)
                    if gpu_active:
                        _ = gpu.vanity_grind_wait(flight, max_matches)
                        gpu_checked = UInt64(batch_size)

                    total_checked += gpu_checked
                    gpu_counter += gpu_checked
                    if cpu_batch > 0:
                        total_checked += UInt64(cpu_batch)
                        gpu_counter += UInt64(cpu_batch)

                if gpu_failed:
                    gpu.destroy()
                else:
                    var elapsed = Float64(perf_counter_ns() - start_ns) / 1e9
                    print("Keys checked:       " + String(total_checked))
                    print("Elapsed:            " + String(elapsed) + "s")
                    if elapsed > 0.0:
                        print("Combined keys/sec:  " + String(Int(Float64(Int(total_checked)) / elapsed)))
                    print("GPU batch:          " + String(batch_size))
                    if cpu_batch > 0:
                        print("CPU batch:          " + String(cpu_batch))
                    gpu.destroy()
                    return
        except:
            pass

    # CPU benchmark (multi-threaded)
    var num_workers = args.num_threads
    if num_workers == 0:
        num_workers = get_num_workers()

    print("Mode: CPU (" + String(num_workers) + " threads)")
    var start_ns = perf_counter_ns()
    var total_checked: UInt64 = UInt64(0)
    var counter: UInt64 = UInt64(0)

    while True:
        var elapsed_s = Float64(perf_counter_ns() - start_ns) / 1e9
        if elapsed_s >= Float64(bench_seconds):
            break

        _ = parallel_search(master_key, counter, batch_size, criteria, num_workers)
        total_checked += UInt64(batch_size)
        counter += UInt64(batch_size)

    var elapsed = Float64(perf_counter_ns() - start_ns) / 1e9
    print("CPU keys checked: " + String(total_checked))
    print("Elapsed:          " + String(elapsed) + "s")
    if elapsed > 0.0:
        print("CPU checks/sec:   " + String(Int(Float64(Int(total_checked)) / elapsed)))
    print("Batch size:       " + String(batch_size))


# ---------------------------------------------------------------------------
# Main search loop
# ---------------------------------------------------------------------------
fn run_search(args: CLIArgs) raises:
    """Main vanity key search loop."""
    if len(args.prefix) == 0 and len(args.contains) == 0 and len(args.suffix) == 0:
        print("Error: At least one of --prefix, --contains, or --suffix is required.")
        return

    var criteria = MatchCriteria(args.prefix, args.contains, args.suffix)

    var master_key: UInt64 = UInt64(0)
    var next_counter: UInt64 = UInt64(0)
    var matches_found = 0
    var seeds_checked: UInt64 = UInt64(0)

    # Try to load checkpoint
    if len(args.checkpoint_path) > 0:
        try:
            var cp = checkpoint_load(args.checkpoint_path)
            master_key = cp.master_key
            next_counter = cp.next_counter
            matches_found = cp.matches_found
            seeds_checked = cp.seeds_checked
            print("Resumed from checkpoint: counter=" + String(next_counter)
                  + " checked=" + String(seeds_checked))
        except:
            pass

    # Generate master key from timer if not loaded
    if master_key == UInt64(0):
        master_key = UInt64(perf_counter_ns())

    var batch_size = args.batch_size

    # ---------- GPU path ----------
    var prefix_only = len(args.prefix) > 0 and len(args.contains) == 0 and len(args.suffix) == 0

    if args.use_gpu:
        try:
            var gpu = MetalGPU(args.kernel_path)
            if gpu.is_available():
                if prefix_only:
                    if batch_size == 0:
                        batch_size = 524288
                    var num_workers = args.num_threads
                    var cpu_batch = 0
                    if num_workers > 0:
                        cpu_batch = 3584 * num_workers

                    if cpu_batch > 0:
                        print("Searching for vanity key (GPU+CPU concurrent mode)")
                    else:
                        print("Searching for vanity key (GPU-only mode)")
                    _print_criteria(args)
                    print("  GPU batch: " + String(batch_size))
                    if cpu_batch > 0:
                        print("  CPU batch: " + String(cpu_batch) + " (" + String(num_workers) + " threads)")
                    print("  Device:    " + gpu.device_name())

                    var max_matches = UInt32(256)
                    var start_ns = perf_counter_ns()
                    var last_report_ns = start_ns
                    var warned_gpu_fallback = False
                    var gpu_failed = False

                    while matches_found < args.count:
                        if args.max_seconds > 0:
                            var elapsed = Float64(perf_counter_ns() - start_ns) / 1e9
                            if elapsed >= Float64(args.max_seconds):
                                print("Time limit reached (" + String(args.max_seconds) + "s)")
                                break

                        # 1. Launch GPU async (returns immediately)
                        var gpu_counter = next_counter
                        var flight = gpu.vanity_grind_async(
                            master_key, gpu_counter, args.prefix,
                            UInt32(batch_size), max_matches,
                        )
                        var gpu_active = flight != 0
                        if not gpu_active and not warned_gpu_fallback:
                            if cpu_batch > 0:
                                print("Warning: GPU grind pipeline unavailable; continuing CPU-only.")
                            else:
                                print("Warning: GPU grind pipeline unavailable; falling back to CPU mode.")
                            warned_gpu_fallback = True
                        if not gpu_active and cpu_batch == 0:
                            gpu_failed = True
                            break

                        # 2. While GPU works, run CPU on a separate counter range
                        var cpu_matches = List[VanityMatch]()
                        if cpu_batch > 0:
                            var cpu_counter = next_counter
                            if gpu_active:
                                cpu_counter += UInt64(batch_size)
                            cpu_matches = parallel_search(
                                master_key, cpu_counter, cpu_batch, criteria, num_workers,
                            )

                        # 3. Collect GPU results
                        var gpu_checked: UInt64 = UInt64(0)
                        if gpu_active:
                            var gpu_result = gpu.vanity_grind_wait(flight, max_matches)
                            gpu_checked = UInt64(batch_size)

                            # Process GPU matches
                            var n_gpu = Int(gpu_result.num_seeds)
                            for i in range(n_gpu):
                                if matches_found >= args.count:
                                    break
                                var seed_buf = List[UInt8](capacity=32)
                                for k in range(32):
                                    seed_buf.append(gpu_result.seed_buffer[i * 64 + k])

                                var keypair = derive_keypair(seed_buf)
                                var pubkey = List[UInt8](capacity=32)
                                for k in range(32, 64):
                                    pubkey.append(keypair[k])
                                var b58 = encode_base58(pubkey)

                                matches_found += 1
                                var vm = VanityMatch(keypair^, b58, gpu_counter + UInt64(i))
                                _handle_match(vm, matches_found, args.count, args.output_path)

                        # Process CPU matches
                        for i in range(len(cpu_matches)):
                            if matches_found < args.count:
                                matches_found += 1
                                _handle_match(cpu_matches[i], matches_found, args.count, args.output_path)

                        next_counter += gpu_checked
                        seeds_checked += gpu_checked
                        if cpu_batch > 0:
                            next_counter += UInt64(cpu_batch)
                            seeds_checked += UInt64(cpu_batch)

                        var now_ns = perf_counter_ns()
                        if Float64(now_ns - last_report_ns) / 1e9 >= 5.0:
                            _report_progress(seeds_checked, start_ns, args.checkpoint_path,
                                             master_key, next_counter, matches_found)
                            last_report_ns = now_ns

                    if gpu_failed:
                        gpu.destroy()
                    else:
                        _print_final(matches_found, seeds_checked, start_ns)
                        gpu.destroy()
                        return
                else:
                    # Contains/suffix: use GPU seed gen + CPU processing
                    if batch_size == 0:
                        batch_size = 65536
                    print("Searching for vanity key (GPU seeds + CPU check)")
                    _print_criteria(args)
                    print("  Batch:    " + String(batch_size))
                    print("  Device:   " + gpu.device_name())

                    var start_ns = perf_counter_ns()
                    var last_report_ns = start_ns

                    while matches_found < args.count:
                        if args.max_seconds > 0:
                            var elapsed = Float64(perf_counter_ns() - start_ns) / 1e9
                            if elapsed >= Float64(args.max_seconds):
                                print("Time limit reached (" + String(args.max_seconds) + "s)")
                                break

                        var num_threads = UInt32(batch_size)
                        var result = gpu.generate_seeds(
                            master_key, next_counter, num_threads,
                            UInt32(1), UInt32(batch_size),
                        )
                        var batch_matches = process_seeds_from_buffer(
                            result.seed_buffer, Int(result.num_seeds), criteria, next_counter,
                        )
                        next_counter += UInt64(result.num_seeds)
                        seeds_checked += UInt64(result.num_seeds)

                        for i in range(len(batch_matches)):
                            if matches_found < args.count:
                                matches_found += 1
                                _handle_match(batch_matches[i], matches_found, args.count, args.output_path)

                        var now_ns = perf_counter_ns()
                        if Float64(now_ns - last_report_ns) / 1e9 >= 5.0:
                            _report_progress(seeds_checked, start_ns, args.checkpoint_path,
                                             master_key, next_counter, matches_found)
                            last_report_ns = now_ns

                    _print_final(matches_found, seeds_checked, start_ns)
                    gpu.destroy()
                    return
            else:
                print("Warning: Metal GPU not available on this device, falling back to CPU")
        except:
            print("Warning: Metal shim not found, falling back to CPU")

    # ---------- CPU path (multi-threaded) ----------
    var num_workers = args.num_threads
    if num_workers == 0:
        num_workers = get_num_workers()

    if batch_size == 0:
        batch_size = 4096 * num_workers

    print("Searching for vanity key (CPU mode, " + String(num_workers) + " threads)")
    _print_criteria(args)
    print("  Batch:    " + String(batch_size))

    var start_ns = perf_counter_ns()
    var last_report_ns = start_ns

    while matches_found < args.count:
        if args.max_seconds > 0:
            var elapsed = Float64(perf_counter_ns() - start_ns) / 1e9
            if elapsed >= Float64(args.max_seconds):
                print("Time limit reached (" + String(args.max_seconds) + "s)")
                break

        var batch_matches = parallel_search(
            master_key, next_counter, batch_size, criteria, num_workers,
        )
        next_counter += UInt64(batch_size)
        seeds_checked += UInt64(batch_size)

        for i in range(len(batch_matches)):
            if matches_found < args.count:
                matches_found += 1
                _handle_match(batch_matches[i], matches_found, args.count, args.output_path)

        var now_ns = perf_counter_ns()
        if Float64(now_ns - last_report_ns) / 1e9 >= 5.0:
            _report_progress(seeds_checked, start_ns, args.checkpoint_path,
                             master_key, next_counter, matches_found)
            last_report_ns = now_ns

    _print_final(matches_found, seeds_checked, start_ns)


# ---------------------------------------------------------------------------
# Entry point
# ---------------------------------------------------------------------------
fn main() raises:
    var args = parse_args()
    if args.show_help:
        return
    if args.bench_mode:
        run_bench(args)
    else:
        run_search(args)
