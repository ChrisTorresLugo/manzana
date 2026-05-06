# =============================================================================
# Threading - Parallel CPU vanity key search
# =============================================================================
# Uses Mojo's parallelize() for multi-core key generation.
# Each thread gets a disjoint counter range and its own precomputed table.
# =============================================================================

from algorithm import parallelize
from memory import UnsafePointer
from sys.info import num_performance_cores

from .ed25519 import BasePointTable, derive_keypair_with_table
from .base58 import encode_base58, encode_base58_check_prefix, check_vanity, check_vanity_with_case
from .prng import generate_seed
from .cpu_worker import VanityMatch, MatchCriteria


fn get_num_workers() -> Int:
    """Get the number of CPU workers to use (performance cores)."""
    var n = num_performance_cores()
    if n < 1:
        return 1
    return n


fn parallel_search(
    master_key: UInt64,
    start_counter: UInt64,
    batch_size: Int,
    criteria: MatchCriteria,
    num_workers: Int,
) -> List[VanityMatch]:
    return parallel_search_case(master_key, start_counter, batch_size, criteria, num_workers, False)


fn parallel_search_case(
    master_key: UInt64,
    start_counter: UInt64,
    batch_size: Int,
    criteria: MatchCriteria,
    num_workers: Int,
    ignore_case: Bool,
) -> List[VanityMatch]:
    """Process a batch of seeds across multiple CPU threads.

    Each thread:
    1. Gets a disjoint counter range
    2. Builds its own BasePointTable (stack-local, no sharing needed)
    3. Generates seeds, derives keys, checks vanity criteria
    4. Writes matches to a shared buffer at its own offset

    Returns all matches found across all threads.
    """
    var seeds_per_worker = batch_size // num_workers
    var remainder = batch_size - (seeds_per_worker * num_workers)

    # Shared match storage: each worker gets a slot for up to 32 matches
    var max_matches_per_worker = 32
    var total_slots = num_workers * max_matches_per_worker

    # Allocate per-worker match count storage
    var match_count_buf = List[Int](capacity=num_workers)
    for _ in range(num_workers):
        match_count_buf.append(0)
    var match_counts = match_count_buf.unsafe_ptr()

    # Allocate per-worker keypair storage (64 bytes per keypair)
    var keypair_buf_size = total_slots * 64
    var keypair_buf = List[UInt8](capacity=keypair_buf_size)
    for _ in range(keypair_buf_size):
        keypair_buf.append(0)
    var keypairs = keypair_buf.unsafe_ptr()

    # Allocate per-worker seed_index storage
    var idx_buf = List[UInt64](capacity=total_slots)
    for _ in range(total_slots):
        idx_buf.append(UInt64(0))
    var seed_indices = idx_buf.unsafe_ptr()

    # Capture search parameters for threads
    var prefix_only = len(criteria.prefix) > 0 and len(criteria.contains) == 0 and len(criteria.suffix) == 0 and not ignore_case

    @parameter
    fn worker(tid: Int):
        var my_offset = UInt64(tid * seeds_per_worker)
        var my_count = seeds_per_worker
        if tid == num_workers - 1:
            my_count += remainder  # last worker handles remainder

        var my_counter = start_counter + my_offset
        var table = BasePointTable()
        var my_matches = 0
        var slot_base = tid * max_matches_per_worker

        for j in range(my_count):
            if my_matches >= max_matches_per_worker:
                break

            var counter = my_counter + UInt64(j)
            var seed = generate_seed(master_key, counter)
            var keypair = derive_keypair_with_table(seed, table)

            var pubkey = List[UInt8](capacity=32)
            for k in range(32, 64):
                pubkey.append(keypair[k])

            var is_match: Bool
            if prefix_only:
                var b58 = encode_base58_check_prefix(pubkey, criteria.prefix)
                is_match = len(b58) > 0
            else:
                var b58 = encode_base58(pubkey)
                is_match = check_vanity_with_case(b58, criteria.prefix, criteria.contains, criteria.suffix, ignore_case)

            if is_match:
                var slot = slot_base + my_matches
                # Copy keypair bytes to shared buffer
                var dest_offset = slot * 64
                for k in range(64):
                    keypairs[dest_offset + k] = keypair[k]
                seed_indices[slot] = counter
                my_matches += 1

        match_counts[tid] = my_matches

    parallelize[worker](num_workers)

    # Collect matches from all workers
    var matches = List[VanityMatch]()
    for tid in range(num_workers):
        var n = match_count_buf[tid]
        var slot_base = tid * max_matches_per_worker
        for m in range(n):
            var slot = slot_base + m
            var kp = List[UInt8](capacity=64)
            var kp_offset = slot * 64
            for k in range(64):
                kp.append(keypair_buf[kp_offset + k])

            # Re-encode pubkey for the match result
            var pubkey = List[UInt8](capacity=32)
            for k in range(32, 64):
                pubkey.append(kp[k])
            var b58 = encode_base58(pubkey)

            matches.append(VanityMatch(kp^, b58, idx_buf[slot]))

    return matches^
