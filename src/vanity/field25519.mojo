# =============================================================================
# Field Arithmetic mod p = 2^255 - 19
# =============================================================================
# 5-limb representation: each limb holds up to 51 bits in a UInt64.
# f = f0 + f1*2^51 + f2*2^102 + f3*2^153 + f4*2^204
#
# Uses donna64 approach with UInt128 helper for 64x64->128 bit products.
# =============================================================================

comptime MASK51: UInt64 = (UInt64(1) << UInt64(51)) - UInt64(1)


# ---------------------------------------------------------------------------
# UInt128 helper for 64x64 -> 128-bit multiplication
# ---------------------------------------------------------------------------
@fieldwise_init
struct U128(ImplicitlyCopyable):
    var lo: UInt64
    var hi: UInt64


fn u128_from(val: UInt64) -> U128:
    return U128(val, UInt64(0))


fn mul64(a: UInt64, b: UInt64) -> U128:
    """Multiply two 64-bit unsigned integers, returning 128-bit result."""
    var a_lo = a & UInt64(0xFFFFFFFF)
    var a_hi = a >> UInt64(32)
    var b_lo = b & UInt64(0xFFFFFFFF)
    var b_hi = b >> UInt64(32)

    var p00 = a_lo * b_lo
    var p01 = a_lo * b_hi
    var p10 = a_hi * b_lo
    var p11 = a_hi * b_hi

    var mid = (p00 >> UInt64(32)) + (p01 & UInt64(0xFFFFFFFF)) + (p10 & UInt64(0xFFFFFFFF))

    var lo = (p00 & UInt64(0xFFFFFFFF)) | ((mid & UInt64(0xFFFFFFFF)) << UInt64(32))
    var hi = p11 + (p01 >> UInt64(32)) + (p10 >> UInt64(32)) + (mid >> UInt64(32))

    return U128(lo, hi)


fn add128(a: U128, b: U128) -> U128:
    var lo = a.lo + b.lo
    var carry: UInt64 = UInt64(1) if lo < a.lo else UInt64(0)
    var hi = a.hi + b.hi + carry
    return U128(lo, hi)


fn shr128(a: U128, n: UInt64) -> UInt64:
    """Right-shift 128-bit value by n bits (0 < n < 64). Returns lower 64 bits."""
    return (a.hi << (UInt64(64) - n)) | (a.lo >> n)


fn lo_mask(a: U128, n: UInt64) -> UInt64:
    """Extract lower n bits (n <= 64)."""
    return a.lo & ((UInt64(1) << n) - UInt64(1))


# ---------------------------------------------------------------------------
# Field element: 5 limbs of 51 bits
# ---------------------------------------------------------------------------
@fieldwise_init
struct Fe(ImplicitlyCopyable):
    var v0: UInt64
    var v1: UInt64
    var v2: UInt64
    var v3: UInt64
    var v4: UInt64


fn fe_zero() -> Fe:
    return Fe(UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0))


fn fe_one() -> Fe:
    return Fe(UInt64(1), UInt64(0), UInt64(0), UInt64(0), UInt64(0))


fn fe_from_bytes(b: List[UInt8]) -> Fe:
    """Load a 32-byte little-endian integer into a field element."""
    var val = List[UInt64](capacity=4)
    for i in range(4):
        var w: UInt64 = UInt64(0)
        for j in range(8):
            w |= UInt64(b[i * 8 + j]) << UInt64(j * 8)
        val.append(w)

    var v0 = val[0] & MASK51
    var v1 = ((val[0] >> UInt64(51)) | (val[1] << UInt64(13))) & MASK51
    var v2 = ((val[1] >> UInt64(38)) | (val[2] << UInt64(26))) & MASK51
    var v3 = ((val[2] >> UInt64(25)) | (val[3] << UInt64(39))) & MASK51
    var v4 = (val[3] >> UInt64(12)) & MASK51

    return Fe(v0, v1, v2, v3, v4)


fn fe_to_bytes(f: Fe) -> List[UInt8]:
    """Convert a fully reduced field element to 32-byte little-endian encoding."""
    var r = fe_reduce(f)

    var t0 = r.v0 | (r.v1 << UInt64(51))
    var t1 = (r.v1 >> UInt64(13)) | (r.v2 << UInt64(38))
    var t2 = (r.v2 >> UInt64(26)) | (r.v3 << UInt64(25))
    var t3 = (r.v3 >> UInt64(39)) | (r.v4 << UInt64(12))

    var out = List[UInt8](capacity=32)
    for i in range(8):
        out.append(UInt8((t0 >> UInt64(i * 8)) & UInt64(0xFF)))
    for i in range(8):
        out.append(UInt8((t1 >> UInt64(i * 8)) & UInt64(0xFF)))
    for i in range(8):
        out.append(UInt8((t2 >> UInt64(i * 8)) & UInt64(0xFF)))
    for i in range(8):
        out.append(UInt8((t3 >> UInt64(i * 8)) & UInt64(0xFF)))
    return out^


fn fe_carry(f: Fe) -> Fe:
    """Carry-propagate a field element."""
    var v0 = f.v0
    var v1 = f.v1
    var v2 = f.v2
    var v3 = f.v3
    var v4 = f.v4

    var c: UInt64 = v0 >> UInt64(51)
    v0 &= MASK51
    v1 += c
    c = v1 >> UInt64(51)
    v1 &= MASK51
    v2 += c
    c = v2 >> UInt64(51)
    v2 &= MASK51
    v3 += c
    c = v3 >> UInt64(51)
    v3 &= MASK51
    v4 += c
    c = v4 >> UInt64(51)
    v4 &= MASK51
    v0 += c * UInt64(19)
    c = v0 >> UInt64(51)
    v0 &= MASK51
    v1 += c

    return Fe(v0, v1, v2, v3, v4)


fn fe_reduce(f: Fe) -> Fe:
    """Fully reduce a field element to canonical form [0, p)."""
    var h = fe_carry(f)
    var v0 = h.v0
    var v1 = h.v1
    var v2 = h.v2
    var v3 = h.v3
    var v4 = h.v4

    # Add 19, check for carry out of bit 255
    var check0 = v0 + UInt64(19)
    var cc: UInt64 = check0 >> UInt64(51)
    check0 &= MASK51
    var check1 = v1 + cc
    cc = check1 >> UInt64(51)
    check1 &= MASK51
    var check2 = v2 + cc
    cc = check2 >> UInt64(51)
    check2 &= MASK51
    var check3 = v3 + cc
    cc = check3 >> UInt64(51)
    check3 &= MASK51
    var check4 = v4 + cc
    cc = check4 >> UInt64(51)
    check4 &= MASK51

    # If cc == 1, value >= p, use the reduced version
    if cc > UInt64(0):
        v0 = check0
        v1 = check1
        v2 = check2
        v3 = check3
        v4 = check4

    return Fe(v0, v1, v2, v3, v4)


fn fe_add(a: Fe, b: Fe) -> Fe:
    return Fe(a.v0 + b.v0, a.v1 + b.v1, a.v2 + b.v2, a.v3 + b.v3, a.v4 + b.v4)


fn fe_sub(a: Fe, b: Fe) -> Fe:
    """Subtract b from a mod p. Adds 2*p to prevent underflow."""
    # 2p limbs: limb0 = 2*(2^51-19) = 2^52-38, limb1..4 = 2*(2^51-1) = 2^52-2
    return fe_carry(Fe(
        (a.v0 + UInt64(0xFFFFFFFFFFFDA)) - b.v0,
        (a.v1 + UInt64(0xFFFFFFFFFFFFE)) - b.v1,
        (a.v2 + UInt64(0xFFFFFFFFFFFFE)) - b.v2,
        (a.v3 + UInt64(0xFFFFFFFFFFFFE)) - b.v3,
        (a.v4 + UInt64(0xFFFFFFFFFFFFE)) - b.v4,
    ))


fn fe_neg(a: Fe) -> Fe:
    """Negate a field element."""
    return fe_sub(fe_zero(), a)


fn fe_mul(a: Fe, b: Fe) -> Fe:
    """Multiply two field elements mod p."""
    var a0 = a.v0
    var a1 = a.v1
    var a2 = a.v2
    var a3 = a.v3
    var a4 = a.v4
    var b0 = b.v0
    var b1 = b.v1
    var b2 = b.v2
    var b3 = b.v3
    var b4 = b.v4

    var b1_19 = b1 * UInt64(19)
    var b2_19 = b2 * UInt64(19)
    var b3_19 = b3 * UInt64(19)
    var b4_19 = b4 * UInt64(19)

    # h0 = a0*b0 + 19*(a1*b4 + a2*b3 + a3*b2 + a4*b1)
    var h0 = mul64(a0, b0)
    h0 = add128(h0, mul64(a1, b4_19))
    h0 = add128(h0, mul64(a2, b3_19))
    h0 = add128(h0, mul64(a3, b2_19))
    h0 = add128(h0, mul64(a4, b1_19))

    var h1 = mul64(a0, b1)
    h1 = add128(h1, mul64(a1, b0))
    h1 = add128(h1, mul64(a2, b4_19))
    h1 = add128(h1, mul64(a3, b3_19))
    h1 = add128(h1, mul64(a4, b2_19))

    var h2 = mul64(a0, b2)
    h2 = add128(h2, mul64(a1, b1))
    h2 = add128(h2, mul64(a2, b0))
    h2 = add128(h2, mul64(a3, b4_19))
    h2 = add128(h2, mul64(a4, b3_19))

    var h3 = mul64(a0, b3)
    h3 = add128(h3, mul64(a1, b2))
    h3 = add128(h3, mul64(a2, b1))
    h3 = add128(h3, mul64(a3, b0))
    h3 = add128(h3, mul64(a4, b4_19))

    var h4 = mul64(a0, b4)
    h4 = add128(h4, mul64(a1, b3))
    h4 = add128(h4, mul64(a2, b2))
    h4 = add128(h4, mul64(a3, b1))
    h4 = add128(h4, mul64(a4, b0))

    # Carry propagation
    var c = shr128(h0, UInt64(51))
    var r0 = lo_mask(h0, UInt64(51))
    h1 = add128(h1, u128_from(c))

    c = shr128(h1, UInt64(51))
    var r1 = lo_mask(h1, UInt64(51))
    h2 = add128(h2, u128_from(c))

    c = shr128(h2, UInt64(51))
    var r2 = lo_mask(h2, UInt64(51))
    h3 = add128(h3, u128_from(c))

    c = shr128(h3, UInt64(51))
    var r3 = lo_mask(h3, UInt64(51))
    h4 = add128(h4, u128_from(c))

    c = shr128(h4, UInt64(51))
    var r4 = lo_mask(h4, UInt64(51))
    r0 += c * UInt64(19)

    c = r0 >> UInt64(51)
    r0 &= MASK51
    r1 += c

    return Fe(r0, r1, r2, r3, r4)


fn fe_sq(a: Fe) -> Fe:
    """Square a field element. Exploits symmetry for 15 mul64 calls (vs 25 in fe_mul)."""
    var a0 = a.v0
    var a1 = a.v1
    var a2 = a.v2
    var a3 = a.v3
    var a4 = a.v4

    # Pre-scale for doubled and 19-reduced cross terms
    var a0_2 = a0 * UInt64(2)
    var a1_2 = a1 * UInt64(2)
    var a1_38 = a1 * UInt64(38)
    var a2_38 = a2 * UInt64(38)
    var a3_38 = a3 * UInt64(38)
    var a3_19 = a3 * UInt64(19)
    var a4_19 = a4 * UInt64(19)

    # h0 = a0² + 2·19·(a1·a4 + a2·a3)
    var h0 = mul64(a0, a0)
    h0 = add128(h0, mul64(a1_38, a4))
    h0 = add128(h0, mul64(a2_38, a3))

    # h1 = 2·a0·a1 + 19·(2·a2·a4 + a3²)
    var h1 = mul64(a0_2, a1)
    h1 = add128(h1, mul64(a2_38, a4))
    h1 = add128(h1, mul64(a3_19, a3))

    # h2 = 2·a0·a2 + a1² + 2·19·a3·a4
    var h2 = mul64(a0_2, a2)
    h2 = add128(h2, mul64(a1, a1))
    h2 = add128(h2, mul64(a3_38, a4))

    # h3 = 2·a0·a3 + 2·a1·a2 + 19·a4²
    var h3 = mul64(a0_2, a3)
    h3 = add128(h3, mul64(a1_2, a2))
    h3 = add128(h3, mul64(a4_19, a4))

    # h4 = 2·a0·a4 + 2·a1·a3 + a2²
    var h4 = mul64(a0_2, a4)
    h4 = add128(h4, mul64(a1_2, a3))
    h4 = add128(h4, mul64(a2, a2))

    # Carry propagation (same as fe_mul)
    var c = shr128(h0, UInt64(51))
    var r0 = lo_mask(h0, UInt64(51))
    h1 = add128(h1, u128_from(c))

    c = shr128(h1, UInt64(51))
    var r1 = lo_mask(h1, UInt64(51))
    h2 = add128(h2, u128_from(c))

    c = shr128(h2, UInt64(51))
    var r2 = lo_mask(h2, UInt64(51))
    h3 = add128(h3, u128_from(c))

    c = shr128(h3, UInt64(51))
    var r3 = lo_mask(h3, UInt64(51))
    h4 = add128(h4, u128_from(c))

    c = shr128(h4, UInt64(51))
    var r4 = lo_mask(h4, UInt64(51))
    r0 += c * UInt64(19)

    c = r0 >> UInt64(51)
    r0 &= MASK51
    r1 += c

    return Fe(r0, r1, r2, r3, r4)


fn fe_pow25523(a: Fe) -> Fe:
    """Compute a^((p-5)/8) = a^(2^252 - 3)."""
    var z2 = fe_sq(a)
    var t = fe_sq(z2)
    t = fe_sq(t)
    var z9 = fe_mul(t, a)
    var z11 = fe_mul(z9, z2)
    t = fe_sq(z11)
    var z_5_0 = fe_mul(t, z9)

    t = fe_sq(z_5_0)
    for _ in range(4):
        t = fe_sq(t)
    var z_10_0 = fe_mul(t, z_5_0)

    t = fe_sq(z_10_0)
    for _ in range(9):
        t = fe_sq(t)
    var z_20_0 = fe_mul(t, z_10_0)

    t = fe_sq(z_20_0)
    for _ in range(19):
        t = fe_sq(t)
    t = fe_mul(t, z_20_0)

    t = fe_sq(t)
    for _ in range(9):
        t = fe_sq(t)
    var z_50_0 = fe_mul(t, z_10_0)

    t = fe_sq(z_50_0)
    for _ in range(49):
        t = fe_sq(t)
    var z_100_0 = fe_mul(t, z_50_0)

    t = fe_sq(z_100_0)
    for _ in range(99):
        t = fe_sq(t)
    t = fe_mul(t, z_100_0)

    t = fe_sq(t)
    for _ in range(49):
        t = fe_sq(t)
    t = fe_mul(t, z_50_0)

    t = fe_sq(t)
    t = fe_sq(t)
    t = fe_mul(t, a)

    return t


fn fe_invert(a: Fe) -> Fe:
    """Compute multiplicative inverse: a^(p-2) mod p."""
    var z2 = fe_sq(a)
    var t = fe_sq(z2)
    t = fe_sq(t)
    var z9 = fe_mul(t, a)
    var z11 = fe_mul(z9, z2)
    t = fe_sq(z11)
    var z_5_0 = fe_mul(t, z9)

    t = fe_sq(z_5_0)
    for _ in range(4):
        t = fe_sq(t)
    var z_10_0 = fe_mul(t, z_5_0)

    t = fe_sq(z_10_0)
    for _ in range(9):
        t = fe_sq(t)
    var z_20_0 = fe_mul(t, z_10_0)

    t = fe_sq(z_20_0)
    for _ in range(19):
        t = fe_sq(t)
    t = fe_mul(t, z_20_0)

    t = fe_sq(t)
    for _ in range(9):
        t = fe_sq(t)
    var z_50_0 = fe_mul(t, z_10_0)

    t = fe_sq(z_50_0)
    for _ in range(49):
        t = fe_sq(t)
    var z_100_0 = fe_mul(t, z_50_0)

    t = fe_sq(z_100_0)
    for _ in range(99):
        t = fe_sq(t)
    t = fe_mul(t, z_100_0)

    t = fe_sq(t)
    for _ in range(49):
        t = fe_sq(t)
    t = fe_mul(t, z_50_0)

    # Final: multiply by a^11 to get a^(2^255 - 21) = a^(p-2)
    t = fe_sq(t)
    for _ in range(4):
        t = fe_sq(t)
    t = fe_mul(t, z11)

    return t


fn fe_is_negative(a: Fe) -> Bool:
    """Check if field element is 'negative' (LSB of canonical encoding is 1)."""
    var bytes = fe_to_bytes(a)
    return (Int(bytes[0]) & 1) == 1


fn fe_is_zero(a: Fe) -> Bool:
    """Check if a field element is zero."""
    var r = fe_reduce(a)
    return r.v0 == UInt64(0) and r.v1 == UInt64(0) and r.v2 == UInt64(0) and r.v3 == UInt64(0) and r.v4 == UInt64(0)
