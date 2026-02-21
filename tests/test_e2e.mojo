# =============================================================================
# Test: End-to-end deterministic vanity key generation
# =============================================================================

from vanity.prng import generate_seed
from vanity.ed25519 import derive_keypair
from vanity.base58 import encode_base58, check_vanity
from vanity.cpu_worker import (
    MatchCriteria, process_seed, process_seeds_cpu_generated,
)


fn test_deterministic_prng() -> Int:
    """Same master_key + counter should always produce the same seed."""
    print("=== Deterministic PRNG ===")
    var passed = 0
    var failed = 0

    var key: UInt64 = UInt64(0xDEADBEEF12345678)
    var ctr: UInt64 = UInt64(42)

    var seed1 = generate_seed(key, ctr)
    var seed2 = generate_seed(key, ctr)

    var same = True
    for i in range(32):
        if seed1[i] != seed2[i]:
            same = False
    if same:
        passed += 1
    else:
        failed += 1
        print("  FAIL: same key+counter produced different seeds")

    # Different counter should produce different seed
    var seed3 = generate_seed(key, UInt64(43))
    var diff = False
    for i in range(32):
        if seed1[i] != seed3[i]:
            diff = True
    if diff:
        passed += 1
    else:
        failed += 1
        print("  FAIL: different counters produced same seed")

    print("  " + String(passed) + " passed, " + String(failed) + " failed")
    return failed


fn test_e2e_pipeline() -> Int:
    """Full pipeline: PRNG -> Ed25519 -> Base58 -> Match."""
    print("=== E2E Pipeline ===")
    var passed = 0
    var failed = 0

    var key: UInt64 = UInt64(0xCAFEBABE00000001)
    var ctr: UInt64 = UInt64(0)

    var seed = generate_seed(key, ctr)

    # Seed should be 32 bytes
    if len(seed) == 32:
        passed += 1
    else:
        failed += 1
        print("  FAIL seed length: " + String(len(seed)))

    var keypair = derive_keypair(seed)

    # Keypair should be 64 bytes
    if len(keypair) == 64:
        passed += 1
    else:
        failed += 1
        print("  FAIL keypair length: " + String(len(keypair)))

    # Extract pubkey and encode
    var pubkey = List[UInt8](capacity=32)
    for i in range(32, 64):
        pubkey.append(keypair[i])
    var b58 = encode_base58(pubkey)

    # Base58 should be 32-44 chars for a Solana pubkey
    if len(b58) >= 32 and len(b58) <= 44:
        passed += 1
    else:
        failed += 1
        print("  FAIL base58 length: " + String(len(b58)) + " (" + b58 + ")")

    print("  Pubkey: " + b58)

    # Deterministic: same input should produce same pubkey
    var seed2 = generate_seed(key, ctr)
    var keypair2 = derive_keypair(seed2)
    var pubkey2 = List[UInt8](capacity=32)
    for i in range(32, 64):
        pubkey2.append(keypair2[i])
    var b58_2 = encode_base58(pubkey2)
    if b58 == b58_2:
        passed += 1
    else:
        failed += 1
        print("  FAIL determinism: got different b58")

    print("  " + String(passed) + " passed, " + String(failed) + " failed")
    return failed


fn test_cpu_batch() -> Int:
    """CPU batch processing finds matches correctly."""
    print("=== CPU Batch Processing ===")
    var passed = 0
    var failed = 0

    # Use a known key/counter that we know produces some output
    var key: UInt64 = UInt64(0x1234567890ABCDEF)
    # Search for prefix "1" which should match ~1.7% of keys
    var criteria = MatchCriteria(String("1"), String(""), String(""))

    var result = process_seeds_cpu_generated(key, UInt64(0), 1000, criteria)

    # Counter should advance
    if result.next_counter == UInt64(1000):
        passed += 1
    else:
        failed += 1
        print("  FAIL counter: " + String(result.next_counter))

    # Should have found some matches (probability ~17 out of 1000)
    if len(result.matches) > 0:
        passed += 1
        # Verify the match is actually valid
        var m = result.matches[0].copy()
        if len(m.keypair) == 64:
            passed += 1
        else:
            failed += 1
            print("  FAIL match keypair length")

        if m.pubkey_b58.startswith("1"):
            passed += 1
        else:
            failed += 1
            print("  FAIL match prefix: " + m.pubkey_b58)
    else:
        failed += 1
        print("  FAIL: no matches found in 1000 seeds with prefix '1'")

    print("  Found " + String(len(result.matches)) + " matches in 1000 seeds")
    print("  " + String(passed) + " passed, " + String(failed) + " failed")
    return failed


fn main() raises:
    var total_failed = 0
    total_failed += test_deterministic_prng()
    total_failed += test_e2e_pipeline()
    total_failed += test_cpu_batch()
    if total_failed > 0:
        raise Error("test_e2e failed: " + String(total_failed) + " checks failed")
