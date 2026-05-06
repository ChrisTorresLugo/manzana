# =============================================================================
# manzana - Solana Vanity Key Generator
# =============================================================================
# CLI entry point. Metal GPU acceleration on Apple Silicon with CPU fallback.
# =============================================================================

from sys import argv
from time import perf_counter_ns
from ffi import external_call

from vanity.base58 import encode_base58, is_base58_pattern
from vanity.ed25519 import derive_keypair
from vanity.gpu_dispatch import MetalGPU
from vanity.cpu_worker import (
    MatchCriteria, VanityMatch, process_seeds_from_buffer,
)
from vanity.checkpoint import Checkpoint, checkpoint_save, checkpoint_load
from vanity.output import write_keypair, format_keypair_json
from vanity.threading import parallel_search, parallel_search_case, get_num_workers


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
    var ignore_case: Bool
    var no_outfile: Bool
    var use_mnemonic: Bool
    var no_bip39_passphrase: Bool
    var word_count: Int
    var language: String
    var derivation_path: String
    var config_path: String
    var bench_search: Bool
    var show_help: Bool


@fieldwise_init
struct ParsedPattern2(ImplicitlyCopyable):
    var first: String
    var count: Int


@fieldwise_init
struct ParsedPattern3(ImplicitlyCopyable):
    var first: String
    var second: String
    var count: Int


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
    var explicit_bench_mode = False
    var kernel_path = String("./kernels/vanity.metal")
    var num_threads = 0
    var ignore_case = False
    var no_outfile = False
    var use_mnemonic = False
    var no_bip39_passphrase = False
    var word_count = 12
    var language = String("english")
    var derivation_path = String("")
    var config_path = String("")
    var bench_search = False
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
        elif arg == "--starts-with" and i + 1 < len(args):
            i += 1
            var parsed = _parse_pattern2(String(args[i]))
            prefix = parsed.first
            count = parsed.count
        elif arg == "--ends-with" and i + 1 < len(args):
            i += 1
            var parsed = _parse_pattern2(String(args[i]))
            suffix = parsed.first
            count = parsed.count
        elif arg == "--starts-and-ends-with" and i + 1 < len(args):
            i += 1
            var parsed = _parse_pattern3(String(args[i]))
            prefix = parsed.first
            suffix = parsed.second
            count = parsed.count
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
            explicit_bench_mode = True
        elif arg == "--bench-search":
            bench_search = True
        elif arg == "--threads" and i + 1 < len(args):
            i += 1
            num_threads = _parse_int(String(args[i]))
        elif arg == "--num-threads" and i + 1 < len(args):
            i += 1
            num_threads = _parse_int(String(args[i]))
        elif arg == "--ignore-case":
            ignore_case = True
        elif arg == "--no-outfile":
            no_outfile = True
        elif arg == "--use-mnemonic":
            use_mnemonic = True
        elif arg == "--no-bip39-passphrase":
            no_bip39_passphrase = True
        elif arg == "--word-count" and i + 1 < len(args):
            i += 1
            word_count = _parse_int(String(args[i]))
        elif arg == "--language" and i + 1 < len(args):
            i += 1
            language = String(args[i])
        elif arg == "--derivation-path":
            if i + 1 < len(args):
                var next = String(args[i + 1])
                if len(next) > 0 and not next.startswith("--"):
                    i += 1
                    derivation_path = String(args[i])
                else:
                    derivation_path = String("m/44'/501'/0'/0'")
            else:
                derivation_path = String("m/44'/501'/0'/0'")
        elif arg == "--config" and i + 1 < len(args):
            i += 1
            config_path = String(args[i])
        elif arg == "--help" or arg == "-h":
            _print_usage()
            show_help = True
        i += 1

    if not explicit_bench_mode:
        bench_mode = False

    return CLIArgs(
        use_gpu, prefix, contains, suffix, count, batch_size,
        max_seconds, output_path, checkpoint_path, bench_mode, kernel_path,
        num_threads, ignore_case, no_outfile, use_mnemonic,
        no_bip39_passphrase, word_count, language, derivation_path,
        config_path, bench_search, show_help,
    )


fn _parse_int(s: String) -> Int:
    var result = 0
    var bytes = s.as_bytes()
    for i in range(len(bytes)):
        var b = Int(bytes[i])
        if b >= 48 and b <= 57:
            result = result * 10 + (b - 48)
    return result


fn _string_from_bytes(mut bytes: List[UInt8]) -> String:
    return String(unsafe_from_utf8=bytes^)


fn _parse_pattern2(s: String) -> ParsedPattern2:
    var bytes = s.as_bytes()
    var first_bytes = List[UInt8]()
    var count_bytes = List[UInt8]()
    var seen_colon = False

    for i in range(len(bytes)):
        if bytes[i] == UInt8(58):  # ':'
            seen_colon = True
        elif not seen_colon:
            first_bytes.append(bytes[i])
        else:
            count_bytes.append(bytes[i])

    var parsed_count = 1
    if len(count_bytes) > 0:
        parsed_count = _parse_int(_string_from_bytes(count_bytes))

    return ParsedPattern2(_string_from_bytes(first_bytes), parsed_count)


fn _parse_pattern3(s: String) -> ParsedPattern3:
    var bytes = s.as_bytes()
    var first_bytes = List[UInt8]()
    var second_bytes = List[UInt8]()
    var count_bytes = List[UInt8]()
    var part = 0

    for i in range(len(bytes)):
        if bytes[i] == UInt8(58):  # ':'
            part += 1
        elif part == 0:
            first_bytes.append(bytes[i])
        elif part == 1:
            second_bytes.append(bytes[i])
        else:
            count_bytes.append(bytes[i])

    var parsed_count = 1
    if len(count_bytes) > 0:
        parsed_count = _parse_int(_string_from_bytes(count_bytes))

    return ParsedPattern3(
        _string_from_bytes(first_bytes),
        _string_from_bytes(second_bytes),
        parsed_count,
    )


fn _print_usage():
    print("Usage: manzana [OPTIONS]")
    print("")
    print("Options:")
    print("  --gpu              Use Metal GPU acceleration (default)")
    print("  --cpu              Use CPU-only mode")
    print("  --prefix <str>     Match base58 pubkey prefix")
    print("  --contains <str>   Match base58 pubkey substring")
    print("  --suffix <str>     Match base58 pubkey suffix")
    print("  --starts-with <PREFIX:COUNT> Solana grind-compatible prefix target")
    print("  --ends-with <SUFFIX:COUNT> Solana grind-compatible suffix target")
    print("  --starts-and-ends-with <PREFIX:SUFFIX:COUNT> Solana grind-compatible target")
    print("  --count <n>        Number of matches to find (default: 1)")
    print("  --batch-size <n>   Seeds per batch (default: auto)")
    print("  --max-seconds <n>  Maximum search time in seconds")
    print("  --threads <n>      CPU threads (CPU mode: auto, GPU prefix mode: 0/off)")
    print("  --num-threads <n>  Alias for --threads")
    print("  --ignore-case      Perform case-insensitive matches")
    print("  --no-outfile       Print matches without writing keypair files")
    print("  --use-mnemonic     Accept Solana grind mnemonic mode flag (CPU search still outputs JSON keypairs)")
    print("  --word-count <n>   Accept mnemonic word count flag")
    print("  --language <lang>  Accept mnemonic language flag")
    print("  --no-bip39-passphrase Accept mnemonic passphrase flag")
    print("  --derivation-path [path] Accept derivation path flag")
    print("  --config <path>    Accept Solana CLI config path flag")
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
    if args.ignore_case:
        print("  Case:     insensitive")


fn _validate_args(args: CLIArgs) -> Bool:
    if args.count < 1:
        print("Error: --count and Solana pattern counts must be positive integers.")
        return False
    if args.num_threads < 0:
        print("Error: thread count must be a non-negative integer.")
        return False
    if args.word_count != 12 and args.word_count != 15 and args.word_count != 18 and args.word_count != 21 and args.word_count != 24:
        print("Error: --word-count must be one of 12, 15, 18, 21, or 24.")
        return False
    if len(args.prefix) > 0 and not is_base58_pattern(args.prefix):
        print("Error: prefix contains characters outside the Base58 alphabet.")
        return False
    if len(args.contains) > 0 and not is_base58_pattern(args.contains):
        print("Error: contains pattern has characters outside the Base58 alphabet.")
        return False
    if len(args.suffix) > 0 and not is_base58_pattern(args.suffix):
        print("Error: suffix contains characters outside the Base58 alphabet.")
        return False
    return True


fn _shell_quote(s: String) -> String:
    var bytes = s.as_bytes()
    var out = String("'")
    for i in range(len(bytes)):
        if bytes[i] == UInt8(39):  # single quote
            out += String("'\\''")
        else:
            var one = List[UInt8](capacity=1)
            one.append(bytes[i])
            out += String(unsafe_from_utf8=one^)
    out += String("'")
    return out


fn run_solana_keygen_grind(args: CLIArgs) raises:
    """Delegate mnemonic grinding to the installed Solana CLI for parity."""
    var command = String("solana-keygen grind --use-mnemonic")
    if args.no_bip39_passphrase:
        command += String(" --no-bip39-passphrase")
    if args.no_outfile:
        command += String(" --no-outfile")
    if args.num_threads > 0:
        command += String(" --num-threads ") + String(args.num_threads)
    if args.word_count > 0:
        command += String(" --word-count ") + String(args.word_count)
    if len(args.language) > 0:
        command += String(" --language ") + _shell_quote(args.language)
    if len(args.derivation_path) > 0:
        command += String(" --derivation-path ") + _shell_quote(args.derivation_path)
    if len(args.config_path) > 0:
        command += String(" --config ") + _shell_quote(args.config_path)

    if len(args.prefix) > 0 and len(args.suffix) > 0 and len(args.contains) == 0:
        command += String(" --starts-and-ends-with ") + _shell_quote(args.prefix + String(":") + args.suffix + String(":") + String(args.count))
    elif len(args.prefix) > 0 and len(args.contains) == 0:
        command += String(" --starts-with ") + _shell_quote(args.prefix + String(":") + String(args.count))
    elif len(args.suffix) > 0 and len(args.contains) == 0:
        command += String(" --ends-with ") + _shell_quote(args.suffix + String(":") + String(args.count))
    else:
        print("Error: solana-keygen grind mnemonic mode supports starts-with, ends-with, or starts-and-ends-with, not --contains.")
        return

    if args.ignore_case:
        command += String(" --ignore-case")

    var cmd = command
    var exit_code = external_call["system", Int32](cmd.as_c_string_slice().unsafe_ptr())
    if exit_code != 0:
        raise Error("solana-keygen grind failed with exit code " + String(exit_code))


fn run_gpu_child_search(args: CLIArgs) raises:
    var exec_args = List[String]()
    exec_args.append(String("./manzana"))
    exec_args.append(String("--bench"))
    exec_args.append(String("--gpu"))
    if len(args.prefix) > 0:
        exec_args.append(String("--prefix"))
        exec_args.append(args.prefix)
    if len(args.contains) > 0:
        exec_args.append(String("--contains"))
        exec_args.append(args.contains)
    if len(args.suffix) > 0:
        exec_args.append(String("--suffix"))
        exec_args.append(args.suffix)
    exec_args.append(String("--count"))
    exec_args.append(String(args.count))
    if args.batch_size > 0:
        exec_args.append(String("--batch-size"))
        exec_args.append(String(args.batch_size))
    if args.max_seconds > 0:
        exec_args.append(String("--max-seconds"))
        exec_args.append(String(args.max_seconds))
    if args.num_threads > 0:
        exec_args.append(String("--threads"))
        exec_args.append(String(args.num_threads))
    if args.no_outfile:
        exec_args.append(String("--no-outfile"))
    if len(args.output_path) > 0:
        exec_args.append(String("--output"))
        exec_args.append(args.output_path)
    if len(args.kernel_path) > 0:
        exec_args.append(String("--kernel"))
        exec_args.append(args.kernel_path)

    var argv_ptrs = List[Int](capacity=len(exec_args) + 1)
    for i in range(len(exec_args)):
        var arg = exec_args[i]
        argv_ptrs.append(Int(arg.as_c_string_slice().unsafe_ptr()))
    argv_ptrs.append(0)

    var path = String("./manzana")
    var exit_code = external_call["execv", Int32](
        path.as_c_string_slice().unsafe_ptr(), argv_ptrs.unsafe_ptr(),
    )
    raise Error("GPU exec search failed with exit code " + String(exit_code))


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
    no_outfile: Bool,
) raises:
    """Write a match to disk and print info."""
    print("Match " + String(match_num) + "/" + String(total)
          + ": " + m.pubkey_b58)
    if no_outfile:
        print("  Keypair: " + format_keypair_json(m.keypair))
    else:
        var out_path = output_path
        if total > 1:
            out_path = output_path + "." + String(match_num)
        write_keypair(out_path, m.keypair)
        print("  Saved to: " + out_path)


fn _run_gpu_prefix_search(
    args: CLIArgs,
    master_key_arg: UInt64,
    start_counter: UInt64,
    start_matches_found: Int,
    start_seeds_checked: UInt64,
    batch_size_arg: Int,
) raises -> Bool:
    """Run the prefix-only GPU path in a small function.

    Metal device creation is reliable in the benchmark and GPU test helpers, but
    has returned unavailable from the larger run_search frame. Keeping this path
    focused also makes GPU fallback diagnostics specific.
    """
    var gpu = MetalGPU(args.kernel_path)
    if not gpu.is_available():
        print("Warning: Metal GPU unavailable (" + gpu.status() + "), falling back to CPU")
        return False

    var master_key = master_key_arg
    if master_key == UInt64(0):
        master_key = UInt64(perf_counter_ns())
    var criteria = MatchCriteria(args.prefix, String(""), String(""))

    var batch_size = batch_size_arg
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
    var next_counter = start_counter
    var matches_found = start_matches_found
    var seeds_checked = start_seeds_checked
    var warned_gpu_fallback = False
    var gpu_failed = False

    while matches_found < args.count:
        if args.max_seconds > 0:
            var elapsed = Float64(perf_counter_ns() - start_ns) / 1e9
            if elapsed >= Float64(args.max_seconds):
                print("Time limit reached (" + String(args.max_seconds) + "s)")
                break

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

        var cpu_matches = List[VanityMatch]()
        if cpu_batch > 0:
            var cpu_counter = next_counter
            if gpu_active:
                cpu_counter += UInt64(batch_size)
            cpu_matches = parallel_search_case(
                master_key, cpu_counter, cpu_batch, criteria, num_workers, args.ignore_case,
            )

        var gpu_checked: UInt64 = UInt64(0)
        if gpu_active:
            var gpu_result = gpu.vanity_grind_wait(flight, max_matches)
            gpu_checked = UInt64(batch_size)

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
                _handle_match(vm, matches_found, args.count, args.output_path, args.no_outfile)

        for i in range(len(cpu_matches)):
            if matches_found < args.count:
                matches_found += 1
                _handle_match(cpu_matches[i], matches_found, args.count, args.output_path, args.no_outfile)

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
        return False

    _print_final(matches_found, seeds_checked, start_ns)
    gpu.destroy()
    return True


# ---------------------------------------------------------------------------
# Benchmark mode
# ---------------------------------------------------------------------------
fn run_bench(args: CLIArgs) raises:
    """Run benchmark for --bench mode."""
    if not args.bench_search:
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

    var criteria = MatchCriteria(String("ZZZZZZ"), String(""), String(""))
    var master_key: UInt64 = UInt64(0xDEADBEEFCAFE1234)

    if args.use_gpu:
        try:
            var gpu = MetalGPU(args.kernel_path)
            if gpu.is_available():
                var real_prefix_search = len(args.prefix) > 0 and len(args.contains) == 0 and len(args.suffix) == 0 and args.count > 0
                if real_prefix_search:
                    criteria = MatchCriteria(args.prefix, String(""), String(""))
                    print("Searching for vanity key (GPU-only mode)")
                    _print_criteria(args)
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
                var matches_found = 0
                var warned_gpu_fallback = False
                var gpu_failed = False

                while True:
                    var elapsed_s = Float64(perf_counter_ns() - start_ns) / 1e9
                    if real_prefix_search and matches_found >= args.count:
                        break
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
                        var gpu_result = gpu.vanity_grind_wait(flight, max_matches)
                        gpu_checked = UInt64(batch_size)
                        if real_prefix_search:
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
                                _handle_match(vm, matches_found, args.count, args.output_path, args.no_outfile)

                    total_checked += gpu_checked
                    gpu_counter += gpu_checked
                    if cpu_batch > 0:
                        total_checked += UInt64(cpu_batch)
                        gpu_counter += UInt64(cpu_batch)

                if gpu_failed:
                    gpu.destroy()
                else:
                    var elapsed = Float64(perf_counter_ns() - start_ns) / 1e9
                    if real_prefix_search:
                        _print_final(matches_found, total_checked, start_ns)
                        gpu.destroy()
                        return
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
    if not _validate_args(args):
        return
    if args.use_mnemonic:
        print("Warning: --use-mnemonic is accepted for CLI compatibility, but mnemonic-derived grinding is not implemented yet.")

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

    if args.use_gpu and prefix_only:
        try:
            if _run_gpu_prefix_search(
                args, master_key, next_counter, matches_found,
                seeds_checked, batch_size,
            ):
                return
        except:
            print("Warning: GPU prefix path failed; falling back to CPU")

    if args.use_gpu and not prefix_only and not args.ignore_case:
        var gpu_stage = String("initializing MetalGPU")
        try:
            var gpu = MetalGPU(args.kernel_path)
            gpu_stage = String("checking Metal availability")
            if gpu.is_available():
                    gpu_stage = String("configuring GPU match search")
                    if batch_size == 0:
                        batch_size = 65536
                    if len(args.contains) == 0:
                        print("Searching for vanity key (GPU prefix/suffix mode)")
                    else:
                        print("Searching for vanity key (GPU seeds + CPU check)")
                    _print_criteria(args)
                    print("  Batch:    " + String(batch_size))
                    print("  Device:   " + gpu.device_name())

                    var start_ns = perf_counter_ns()
                    var last_report_ns = start_ns

                    while matches_found < args.count:
                        gpu_stage = String("checking GPU seed search limits")
                        if args.max_seconds > 0:
                            var elapsed = Float64(perf_counter_ns() - start_ns) / 1e9
                            if elapsed >= Float64(args.max_seconds):
                                print("Time limit reached (" + String(args.max_seconds) + "s)")
                                break

                        var num_threads = UInt32(batch_size)
                        var batch_matches = List[VanityMatch]()
                        if len(args.contains) == 0:
                            gpu_stage = String("running GPU prefix/suffix grind")
                            var max_matches = UInt32(256)
                            var result = gpu.vanity_grind_match(
                                master_key, next_counter, args.prefix, args.suffix,
                                num_threads, max_matches,
                            )
                            var n_gpu = Int(result.num_seeds)
                            for i in range(n_gpu):
                                var seed_buf = List[UInt8](capacity=32)
                                for k in range(32):
                                    seed_buf.append(result.seed_buffer[i * 64 + k])
                                var keypair = derive_keypair(seed_buf)
                                var pubkey = List[UInt8](capacity=32)
                                for k in range(32, 64):
                                    pubkey.append(keypair[k])
                                var b58 = encode_base58(pubkey)
                                batch_matches.append(VanityMatch(keypair^, b58, next_counter + UInt64(i)))
                        else:
                            gpu_stage = String("generating seeds on GPU")
                            var result = gpu.generate_seeds(
                                master_key, next_counter, num_threads,
                                UInt32(1), UInt32(batch_size),
                            )
                            batch_matches = process_seeds_from_buffer(
                                result.seed_buffer, Int(result.num_seeds), criteria, next_counter,
                            )
                        next_counter += UInt64(batch_size)
                        seeds_checked += UInt64(batch_size)

                        for i in range(len(batch_matches)):
                            if matches_found < args.count:
                                matches_found += 1
                                _handle_match(batch_matches[i], matches_found, args.count, args.output_path, args.no_outfile)

                        var now_ns = perf_counter_ns()
                        if Float64(now_ns - last_report_ns) / 1e9 >= 5.0:
                            _report_progress(seeds_checked, start_ns, args.checkpoint_path,
                                             master_key, next_counter, matches_found)
                            last_report_ns = now_ns

                    _print_final(matches_found, seeds_checked, start_ns)
                    gpu.destroy()
                    return
            else:
                print("Warning: Metal GPU unavailable (" + gpu.status() + "), falling back to CPU")
        except:
            print("Warning: GPU path failed during " + gpu_stage + "; falling back to CPU")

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

        var batch_matches = parallel_search_case(
            master_key, next_counter, batch_size, criteria, num_workers, args.ignore_case,
        )
        next_counter += UInt64(batch_size)
        seeds_checked += UInt64(batch_size)

        for i in range(len(batch_matches)):
            if matches_found < args.count:
                matches_found += 1
                _handle_match(batch_matches[i], matches_found, args.count, args.output_path, args.no_outfile)

        var now_ns = perf_counter_ns()
        if Float64(now_ns - last_report_ns) / 1e9 >= 5.0:
            _report_progress(seeds_checked, start_ns, args.checkpoint_path,
                             master_key, next_counter, matches_found)
            last_report_ns = now_ns

    _print_final(matches_found, seeds_checked, start_ns)


fn run_cpu_search(args: CLIArgs) raises:
    var cpu_args = CLIArgs(
        False, args.prefix, args.contains, args.suffix, args.count,
        args.batch_size, args.max_seconds, args.output_path,
        args.checkpoint_path, args.bench_mode, args.kernel_path,
        args.num_threads, args.ignore_case, args.no_outfile,
        args.use_mnemonic, args.no_bip39_passphrase, args.word_count,
        args.language, args.derivation_path, args.config_path,
        True, args.show_help,
    )
    run_search(cpu_args)


fn run_search_entry(args: CLIArgs) raises:
    if len(args.prefix) == 0 and len(args.contains) == 0 and len(args.suffix) == 0:
        print("Error: At least one of --prefix, --contains, or --suffix is required.")
        return
    if args.use_mnemonic:
        if not _validate_args(args):
            return
        run_solana_keygen_grind(args)
        return

    var prefix_only = len(args.prefix) > 0 and len(args.contains) == 0 and len(args.suffix) == 0
    if args.use_gpu and prefix_only:
        var master_key: UInt64 = UInt64(0)
        var next_counter: UInt64 = UInt64(0)
        var matches_found = 0
        var seeds_checked: UInt64 = UInt64(0)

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

        try:
            if _run_gpu_prefix_search(
                args, master_key, next_counter, matches_found,
                seeds_checked, args.batch_size,
            ):
                return
        except:
            print("Warning: GPU prefix path failed; falling back to CPU")

        run_cpu_search(args)
        return

    if not _validate_args(args):
        return
    run_search(args)


fn run_gpu_prefix_entry(args: CLIArgs) raises:
    if not _validate_args(args):
        return
    if args.use_mnemonic:
        run_solana_keygen_grind(args)
        return
    var bench_args = CLIArgs(
        args.use_gpu, args.prefix, args.contains, args.suffix, args.count,
        args.batch_size, args.max_seconds, args.output_path,
        args.checkpoint_path, True, args.kernel_path,
        args.num_threads, args.ignore_case, args.no_outfile,
        args.use_mnemonic, args.no_bip39_passphrase, args.word_count,
        args.language, args.derivation_path, args.config_path,
        True, args.show_help,
    )
    try:
        run_bench(bench_args)
        return
    except:
        print("Warning: GPU prefix path failed; falling back to CPU")

    run_cpu_search(args)


# ---------------------------------------------------------------------------
# Entry point
# ---------------------------------------------------------------------------
fn main() raises:
    var args = parse_args()
    if args.show_help:
        return
    if args.bench_mode:
        run_bench(args)
    elif args.use_gpu and len(args.prefix) > 0 and len(args.contains) == 0 and len(args.suffix) == 0:
        run_gpu_prefix_entry(args)
    else:
        run_search_entry(args)
