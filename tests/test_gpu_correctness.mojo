# Test: verify GPU vanity_grind produces correct pubkeys
# by comparing GPU-found seeds' pubkeys with CPU-derived pubkeys.
# Also tests a trivially-matching kernel to isolate the issue.

from vanity.gpu_dispatch import MetalGPU
from vanity.ed25519 import derive_keypair
from vanity.base58 import encode_base58
from vanity.prng import generate_seed


fn main() raises:
    print("=== GPU Correctness Test ===")

    var gpu = MetalGPU("./kernels/vanity.metal")
    if not gpu.is_available():
        print("SKIP: Metal GPU not available")
        return

    print("Device: " + gpu.device_name())

    # Test 1: Generate seeds via GPU generate_seeds, derive pubkey on CPU
    print("\n--- Test 1: CPU keypair from known counter ---")
    var master_key = UInt64(0xDEADBEEFCAFE1234)
    var counter = UInt64(0)

    var seed = generate_seed(master_key, counter)
    var keypair = derive_keypair(seed)
    var pubkey = List[UInt8](capacity=32)
    for k in range(32, 64):
        pubkey.append(keypair[k])
    var b58 = encode_base58(pubkey)
    print("  CPU pubkey[0]: " + b58)

    # Test 2: Use GPU vanity_grind with a very short prefix that should match quickly
    print("\n--- Test 2: GPU vanity_grind with prefix matching ---")

    # First, let's find what the first CPU-generated key's first char is
    var first_char = String("")
    if len(b58) > 0:
        var fb = List[UInt8](capacity=1)
        fb.append(b58.as_bytes()[0])
        first_char = String(unsafe_from_utf8=fb^)
    print("  First key starts with: '" + first_char + "'")

    # Try single-char prefixes to find any that match
    var test_prefixes = List[String]()
    test_prefixes.append(String("A"))
    test_prefixes.append(String("1"))
    test_prefixes.append(String("B"))
    test_prefixes.append(String("C"))
    test_prefixes.append(first_char)

    for pi in range(len(test_prefixes)):
        var prefix = test_prefixes[pi]
        var result = gpu.vanity_grind(
            master_key, UInt64(0), prefix,
            UInt32(4096), UInt32(256),
        )
        print("  Prefix '" + prefix + "': " + String(Int(result.num_seeds)) + " matches in 4096 keys")

        # If matches found, verify them
        if result.num_seeds > UInt32(0):
            # Extract first matching seed
            var match_seed = List[UInt8](capacity=32)
            for k in range(32):
                match_seed.append(result.seed_buffer[k])

            # Derive keypair on CPU from the GPU-found seed
            var cpu_kp = derive_keypair(match_seed)
            var cpu_pk = List[UInt8](capacity=32)
            for k in range(32, 64):
                cpu_pk.append(cpu_kp[k])
            var cpu_b58 = encode_base58(cpu_pk)
            print("    GPU match -> CPU pubkey: " + cpu_b58)

            # Check if prefix actually matches
            var matches = True
            var pref_bytes = prefix.as_bytes()
            var b58_bytes = cpu_b58.as_bytes()
            for k in range(len(pref_bytes)):
                if k < len(b58_bytes):
                    if pref_bytes[k] != b58_bytes[k]:
                        matches = False
                        break
            if matches:
                print("    PASS: prefix matches")
            else:
                print("    FAIL: prefix does NOT match")

    # Test 2b: Empty prefix - compare GPU pubkey vs CPU pubkey
    print("\n--- Test 2b: GPU vs CPU pubkey comparison ---")
    var empty_result = gpu.vanity_grind(
        master_key, UInt64(0), String(""),
        UInt32(10), UInt32(10),
    )
    print("  Matches: " + String(Int(empty_result.num_seeds)) + " / 10")

    var mismatches = 0
    for si in range(min(Int(empty_result.num_seeds), 5)):
        # Extract GPU seed (bytes 0-31) and GPU pubkey (bytes 32-63)
        var gpu_seed = List[UInt8](capacity=32)
        var gpu_pubkey = List[UInt8](capacity=32)
        for k in range(32):
            gpu_seed.append(empty_result.seed_buffer[si * 64 + k])
        for k in range(32):
            gpu_pubkey.append(empty_result.seed_buffer[si * 64 + 32 + k])

        # Derive pubkey on CPU from same seed
        var cpu_kp = derive_keypair(gpu_seed)
        var cpu_pubkey = List[UInt8](capacity=32)
        for k in range(32, 64):
            cpu_pubkey.append(cpu_kp[k])

        # Compare
        var match_ok = True
        for k in range(32):
            if gpu_pubkey[k] != cpu_pubkey[k]:
                match_ok = False
                break

        var gpu_b58 = encode_base58(gpu_pubkey)
        var cpu_b58 = encode_base58(cpu_pubkey)

        if match_ok:
            print("  Seed " + String(si) + ": MATCH  " + cpu_b58)
        else:
            mismatches += 1
            print("  Seed " + String(si) + ": MISMATCH")
            print("    GPU pubkey: " + gpu_b58)
            print("    CPU pubkey: " + cpu_b58)
            # Print first differing byte
            for k in range(32):
                if gpu_pubkey[k] != cpu_pubkey[k]:
                    print("    First diff at byte " + String(k) + ": GPU=" + String(Int(gpu_pubkey[k])) + " CPU=" + String(Int(cpu_pubkey[k])))
                    break

    if mismatches == 0:
        print("  All sampled pubkeys match between GPU and CPU.")
    else:
        print("  " + String(mismatches) + " mismatches detected.")

    # Test 3: GPU suffix and starts+ends matching.
    print("\n--- Test 3: GPU suffix and starts+ends matching ---")
    var suffix_result = gpu.vanity_grind_match(
        master_key, UInt64(0), String(""), String("Ys"),
        UInt32(4096), UInt32(256),
    )
    print("  Suffix 'Ys': " + String(Int(suffix_result.num_seeds)) + " matches in 4096 keys")
    if suffix_result.num_seeds == UInt32(0):
        raise Error("test_gpu_correctness failed: expected suffix match")

    var suffix_seed = List[UInt8](capacity=32)
    for k in range(32):
        suffix_seed.append(suffix_result.seed_buffer[k])
    var suffix_kp = derive_keypair(suffix_seed)
    var suffix_pk = List[UInt8](capacity=32)
    for k in range(32, 64):
        suffix_pk.append(suffix_kp[k])
    var suffix_b58 = encode_base58(suffix_pk)
    if suffix_b58.endswith("Ys"):
        print("    PASS suffix match: " + suffix_b58)
    else:
        raise Error("test_gpu_correctness failed: suffix result did not end with Ys: " + suffix_b58)

    var both_result = gpu.vanity_grind_match(
        master_key, UInt64(0), String("7"), String("Ys"),
        UInt32(4096), UInt32(256),
    )
    print("  Prefix '7' + suffix 'Ys': " + String(Int(both_result.num_seeds)) + " matches in 4096 keys")
    if both_result.num_seeds == UInt32(0):
        raise Error("test_gpu_correctness failed: expected starts-and-ends match")

    var both_seed = List[UInt8](capacity=32)
    for k in range(32):
        both_seed.append(both_result.seed_buffer[k])
    var both_kp = derive_keypair(both_seed)
    var both_pk = List[UInt8](capacity=32)
    for k in range(32, 64):
        both_pk.append(both_kp[k])
    var both_b58 = encode_base58(both_pk)
    if both_b58.startswith("7") and both_b58.endswith("Ys"):
        print("    PASS starts-and-ends match: " + both_b58)
    else:
        raise Error("test_gpu_correctness failed: starts-and-ends result mismatch: " + both_b58)

    gpu.destroy()
    print("\n=== Done ===")
    if mismatches > 0:
        raise Error("test_gpu_correctness failed: sampled GPU pubkeys differed from CPU")
