# =============================================================================
# Philox-4x32-10 Counter-Based PRNG
# =============================================================================
# Deterministic PRNG designed for parallel use and checkpointing.
# Identical algorithm to the Metal kernel so CPU and GPU produce
# the same sequences given the same (key, counter) inputs.
#
# Each call to philox4x32_10 produces 16 bytes (4 x uint32).
# Two calls with sub_counter=0,1 produce a 32-byte seed.
# =============================================================================

comptime PHILOX_M0: UInt32 = 0xD2511F53
comptime PHILOX_M1: UInt32 = 0xCD9E8D57
comptime PHILOX_W0: UInt32 = 0x9E3779B9
comptime PHILOX_W1: UInt32 = 0xBB67AE85


# ---------------------------------------------------------------------------
# Helper struct: pair of UInt32 values (replaces tuple returns)
# ---------------------------------------------------------------------------
@fieldwise_init
struct U32Pair(ImplicitlyCopyable):
    """A pair of UInt32 values (lo, hi) for mulhilo32 results."""
    var lo: UInt32
    var hi: UInt32


# ---------------------------------------------------------------------------
# 4 x UInt32 counter state
# ---------------------------------------------------------------------------
@fieldwise_init
struct Philox4x32(ImplicitlyCopyable):
    """4 x UInt32 counter state for Philox PRNG."""
    var c0: UInt32
    var c1: UInt32
    var c2: UInt32
    var c3: UInt32


# ---------------------------------------------------------------------------
# Core functions
# ---------------------------------------------------------------------------
fn mulhilo32(a: UInt32, b: UInt32) -> U32Pair:
    """32-bit multiply returning (low, high) as a U32Pair."""
    var product = UInt64(a) * UInt64(b)
    return U32Pair(UInt32(product & 0xFFFFFFFF), UInt32(product >> 32))


fn philox4x32_round(ctr: Philox4x32, key0: UInt32, key1: UInt32) -> Philox4x32:
    """Single Philox round."""
    var p0 = mulhilo32(ctr.c0, PHILOX_M0)
    var p1 = mulhilo32(ctr.c2, PHILOX_M1)
    return Philox4x32(
        p1.hi ^ ctr.c1 ^ key0,
        p1.lo,
        p0.hi ^ ctr.c3 ^ key1,
        p0.lo,
    )


fn philox4x32_10(counter: Philox4x32, key0: UInt32, key1: UInt32) -> Philox4x32:
    """Philox-4x32-10: 10 rounds of mixing."""
    var ctr = counter
    var k0 = key0
    var k1 = key1
    for _ in range(10):
        ctr = philox4x32_round(ctr, k0, k1)
        k0 += PHILOX_W0
        k1 += PHILOX_W1
    return ctr


# ---------------------------------------------------------------------------
# Byte helpers
# ---------------------------------------------------------------------------
fn _append_u32_le(mut out: List[UInt8], val: UInt32):
    """Append a UInt32 as 4 little-endian bytes."""
    out.append(UInt8(val & 0xFF))
    out.append(UInt8((val >> 8) & 0xFF))
    out.append(UInt8((val >> 16) & 0xFF))
    out.append(UInt8((val >> 24) & 0xFF))


# ---------------------------------------------------------------------------
# Seed generation
# ---------------------------------------------------------------------------
fn generate_seed(master_key: UInt64, counter: UInt64) -> List[UInt8]:
    """Generate a deterministic 32-byte seed from master key and counter.

    Uses two Philox-4x32-10 calls (sub_counter 0 and 1) to produce
    32 bytes. This matches the Metal kernel's seed generation exactly.
    """
    var key0 = UInt32(master_key & 0xFFFFFFFF)
    var key1 = UInt32(master_key >> 32)

    var ctr_lo = UInt32(counter & 0xFFFFFFFF)
    var ctr_hi = UInt32(counter >> 32)

    # First 16 bytes: sub_counter = 0
    var ctr_a = Philox4x32(ctr_lo, ctr_hi, UInt32(0), UInt32(0))
    var rand_a = philox4x32_10(ctr_a, key0, key1)

    # Last 16 bytes: sub_counter = 1
    var ctr_b = Philox4x32(ctr_lo, ctr_hi, UInt32(1), UInt32(0))
    var rand_b = philox4x32_10(ctr_b, key0, key1)

    # Pack into 32-byte seed (little-endian)
    var seed = List[UInt8](capacity=32)
    _append_u32_le(seed, rand_a.c0)
    _append_u32_le(seed, rand_a.c1)
    _append_u32_le(seed, rand_a.c2)
    _append_u32_le(seed, rand_a.c3)
    _append_u32_le(seed, rand_b.c0)
    _append_u32_le(seed, rand_b.c1)
    _append_u32_le(seed, rand_b.c2)
    _append_u32_le(seed, rand_b.c3)

    return seed^


fn generate_seeds_batch(
    master_key: UInt64, start_counter: UInt64, count: Int
) -> List[List[UInt8]]:
    """Generate a batch of deterministic seeds on CPU."""
    var seeds = List[List[UInt8]](capacity=count)
    for i in range(count):
        seeds.append(generate_seed(master_key, start_counter + i))
    return seeds^
