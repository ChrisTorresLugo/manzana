# =============================================================================
# CPU Worker - Seed processing pipeline
# =============================================================================
# Processes candidate seeds through Ed25519 + Base58 + Match pipeline.
# =============================================================================

from .ed25519 import derive_keypair, derive_pubkey, derive_keypair_with_table, BasePointTable
from .base58 import encode_base58, encode_base58_check_prefix, check_vanity, check_vanity_with_case


@fieldwise_init
struct VanityMatch(Copyable):
    """A successful vanity key match."""
    var keypair: List[UInt8]
    var pubkey_b58: String
    var seed_index: UInt64


@fieldwise_init
struct MatchCriteria(ImplicitlyCopyable):
    """Vanity matching criteria."""
    var prefix: String
    var contains: String
    var suffix: String


@fieldwise_init
struct CpuBatchResult(Copyable):
    """Result from CPU batch processing."""
    var matches: List[VanityMatch]
    var next_counter: UInt64


fn process_seed(
    seed: List[UInt8],
    criteria: MatchCriteria,
    seed_index: UInt64,
) -> VanityMatch:
    """Process a single seed through the full pipeline."""
    var keypair = derive_keypair(seed)

    var pubkey = List[UInt8](capacity=32)
    for i in range(32, 64):
        pubkey.append(keypair[i])
    var pubkey_b58 = encode_base58(pubkey)

    if check_vanity(pubkey_b58, criteria.prefix, criteria.contains, criteria.suffix):
        return VanityMatch(keypair^, pubkey_b58, seed_index)

    var empty = List[UInt8]()
    return VanityMatch(empty^, String(""), seed_index)


fn process_seed_with_table_case(
    seed: List[UInt8],
    criteria: MatchCriteria,
    seed_index: UInt64,
    table: BasePointTable,
    ignore_case: Bool,
) -> VanityMatch:
    """Process a single seed using precomputed table and optional ignore-case matching."""
    var keypair = derive_keypair_with_table(seed, table)

    var pubkey = List[UInt8](capacity=32)
    for i in range(32, 64):
        pubkey.append(keypair[i])

    var prefix_only = len(criteria.prefix) > 0 and len(criteria.contains) == 0 and len(criteria.suffix) == 0
    if prefix_only and not ignore_case:
        var pubkey_b58 = encode_base58_check_prefix(pubkey, criteria.prefix)
        if len(pubkey_b58) > 0:
            return VanityMatch(keypair^, pubkey_b58, seed_index)
        var empty = List[UInt8]()
        return VanityMatch(empty^, String(""), seed_index)

    var pubkey_b58 = encode_base58(pubkey)
    if check_vanity_with_case(pubkey_b58, criteria.prefix, criteria.contains, criteria.suffix, ignore_case):
        return VanityMatch(keypair^, pubkey_b58, seed_index)

    var empty = List[UInt8]()
    return VanityMatch(empty^, String(""), seed_index)


fn process_seed_with_table(
    seed: List[UInt8],
    criteria: MatchCriteria,
    seed_index: UInt64,
    table: BasePointTable,
) -> VanityMatch:
    """Process a single seed using precomputed base point table."""
    var keypair = derive_keypair_with_table(seed, table)

    var pubkey = List[UInt8](capacity=32)
    for i in range(32, 64):
        pubkey.append(keypair[i])

    # Use prefix-optimized encoder for prefix-only searches
    var prefix_only = len(criteria.prefix) > 0 and len(criteria.contains) == 0 and len(criteria.suffix) == 0
    if prefix_only:
        var pubkey_b58 = encode_base58_check_prefix(pubkey, criteria.prefix)
        if len(pubkey_b58) > 0:
            return VanityMatch(keypair^, pubkey_b58, seed_index)
        var empty = List[UInt8]()
        return VanityMatch(empty^, String(""), seed_index)

    var pubkey_b58 = encode_base58(pubkey)
    if check_vanity(pubkey_b58, criteria.prefix, criteria.contains, criteria.suffix):
        return VanityMatch(keypair^, pubkey_b58, seed_index)

    var empty = List[UInt8]()
    return VanityMatch(empty^, String(""), seed_index)


fn process_seeds_from_buffer(
    seed_buffer: List[UInt8],
    num_seeds: Int,
    criteria: MatchCriteria,
    start_counter: UInt64,
) -> List[VanityMatch]:
    """Process a buffer of contiguous 32-byte seeds using precomputed table."""
    var matches = List[VanityMatch]()
    var table = BasePointTable()

    for i in range(num_seeds):
        var offset = i * 32
        var seed = List[UInt8](capacity=32)
        for j in range(32):
            seed.append(seed_buffer[offset + j])

        var result = process_seed_with_table(seed, criteria, start_counter + UInt64(i), table)
        if len(result.keypair) > 0:
            matches.append(result^)

    return matches^


fn process_seeds_cpu_generated(
    master_key: UInt64,
    start_counter: UInt64,
    batch_size: Int,
    criteria: MatchCriteria,
) -> CpuBatchResult:
    """Generate and process seeds entirely on CPU (fallback mode)."""
    from .prng import generate_seed

    var matches = List[VanityMatch]()
    var counter = start_counter
    var table = BasePointTable()

    for _ in range(batch_size):
        var seed = generate_seed(master_key, counter)
        var result = process_seed_with_table(seed, criteria, counter, table)
        if len(result.keypair) > 0:
            matches.append(result^)
        counter += UInt64(1)

    return CpuBatchResult(matches^, counter)
