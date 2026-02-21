# =============================================================================
# Test: checkpoint save/load roundtrip
# =============================================================================

from time import perf_counter_ns
from vanity.checkpoint import Checkpoint, checkpoint_save, checkpoint_load


fn main() raises:
    print("=== Checkpoint Roundtrip Test ===")

    var path = String("/tmp/manzana-checkpoint-") + String(perf_counter_ns()) + String(".txt")

    var original = Checkpoint(
        UInt64(0xDEADBEEFCAFE1234),
        UInt64(0x0123456789ABCDEF),
        123456,
        UInt64(0x0FEDCBA987654321),
    )

    checkpoint_save(path, original)
    var loaded = checkpoint_load(path)

    var failed = 0

    if loaded.master_key != original.master_key:
        failed += 1
        print("  FAIL master_key")

    if loaded.next_counter != original.next_counter:
        failed += 1
        print("  FAIL next_counter")

    if loaded.matches_found != original.matches_found:
        failed += 1
        print("  FAIL matches_found")

    if loaded.seeds_checked != original.seeds_checked:
        failed += 1
        print("  FAIL seeds_checked")

    if failed == 0:
        print("  PASS")
    else:
        raise Error("test_checkpoint_roundtrip failed: " + String(failed) + " field mismatches")
