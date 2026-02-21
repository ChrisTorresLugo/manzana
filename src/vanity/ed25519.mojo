# =============================================================================
# Ed25519 Key Derivation (Pure Mojo)
# =============================================================================
# Implements Ed25519 public key derivation from a 32-byte seed:
#   1. h = SHA-512(seed)
#   2. Clamp h[0:32] to get scalar a
#   3. A = a * B (base point scalar multiplication)
#   4. Encode A as 32 bytes (y-coordinate + sign bit)
#
# Extended twisted Edwards coordinates (X, Y, Z, T)
# Curve: -x^2 + y^2 = 1 + d*x^2*y^2, d = -121665/121666 mod p
# =============================================================================

from .sha512 import sha512_32
from .field25519 import (
    Fe, fe_zero, fe_one, fe_add, fe_sub, fe_neg,
    fe_mul, fe_sq, fe_invert, fe_carry, fe_reduce,
    fe_from_bytes, fe_to_bytes, fe_is_negative, fe_is_zero,
    fe_pow25523,
)


# ---------------------------------------------------------------------------
# Extended point: (X, Y, Z, T) where x=X/Z, y=Y/Z, x*y=T/Z
# ---------------------------------------------------------------------------
@fieldwise_init
struct GePoint(ImplicitlyCopyable):
    var x: Fe
    var y: Fe
    var z: Fe
    var t: Fe


fn ge_neutral() -> GePoint:
    """The neutral element (identity) on the curve."""
    return GePoint(fe_zero(), fe_one(), fe_one(), fe_zero())


# ---------------------------------------------------------------------------
# Precomputed curve constants as Fe limb literals
# (Avoids per-call fe_from_bytes + field inversion)
# ---------------------------------------------------------------------------
@always_inline
fn _fe_d() -> Fe:
    """Curve constant d = -121665/121666 mod p."""
    return Fe(
        UInt64(929955233495203), UInt64(466365720129213),
        UInt64(1662059464998953), UInt64(2033849074728123),
        UInt64(1442794654840575),
    )

@always_inline
fn _fe_d2() -> Fe:
    """2 * d mod p."""
    return Fe(
        UInt64(1859910466990425), UInt64(932731440258426),
        UInt64(1072319116312658), UInt64(1815898335770999),
        UInt64(633789495995903),
    )

@always_inline
fn _base_point() -> GePoint:
    """Ed25519 base point B with precomputed Fe limb coordinates."""
    return GePoint(
        # X coordinate
        Fe(UInt64(1738742601995546), UInt64(1146398526822698),
           UInt64(2070867633025821), UInt64(562264141797630),
           UInt64(587772402128613)),
        # Y coordinate (= 4/5 mod p)
        Fe(UInt64(1801439850948184), UInt64(1351079888211148),
           UInt64(450359962737049), UInt64(900719925474099),
           UInt64(1801439850948198)),
        # Z = 1
        fe_one(),
        # T = X * Y mod p
        Fe(UInt64(1841354044333475), UInt64(16398895984059),
           UInt64(755974180946558), UInt64(900171276175154),
           UInt64(1821297809914039)),
    )


# ---------------------------------------------------------------------------
# Precomputed base point table for 4-bit windowed scalar multiplication.
# table[i] = i * B for i = 0..15. Computed once, reused for all key derivations.
# ---------------------------------------------------------------------------
struct BasePointTable:
    """Table of 16 precomputed base point multiples for windowed scalar mult."""
    var points: InlineArray[GePoint, 16]

    fn __init__(out self):
        self.points = InlineArray[GePoint, 16](fill=ge_neutral())
        var base = _base_point()
        # points[0] = neutral (already set by fill)
        self.points[1] = base
        for i in range(2, 16):
            self.points[i] = ge_add(self.points[i - 1], base)


# ---------------------------------------------------------------------------
# Point arithmetic
# ---------------------------------------------------------------------------
fn ge_add(p: GePoint, q: GePoint) -> GePoint:
    """Add two points in extended coordinates."""
    var d2 = _fe_d2()

    var a = fe_mul(fe_sub(p.y, p.x), fe_sub(q.y, q.x))
    var b = fe_mul(fe_add(p.y, p.x), fe_add(q.y, q.x))
    var c = fe_mul(fe_mul(p.t, q.t), d2)
    var dd = fe_mul(p.z, q.z)
    dd = fe_add(dd, dd)

    var e = fe_sub(b, a)
    var f = fe_sub(dd, c)
    var g = fe_add(dd, c)
    var h = fe_add(b, a)

    return GePoint(fe_mul(e, f), fe_mul(g, h), fe_mul(f, g), fe_mul(e, h))


fn ge_double(p: GePoint) -> GePoint:
    """Double a point in extended coordinates."""
    var a = fe_sq(p.x)
    var b = fe_sq(p.y)
    var c = fe_sq(p.z)
    c = fe_add(c, c)
    var dd = fe_neg(a)  # a_coeff = -1 for Ed25519

    var e = fe_add(p.x, p.y)
    e = fe_sq(e)
    e = fe_sub(e, a)
    e = fe_sub(e, b)

    var g = fe_add(dd, b)
    var f = fe_sub(g, c)
    var h = fe_sub(dd, b)

    return GePoint(fe_mul(e, f), fe_mul(g, h), fe_mul(f, g), fe_mul(e, h))


fn ge_scalar_mult_windowed(scalar: List[UInt8], table: BasePointTable) -> GePoint:
    """4-bit fixed-window scalar multiplication using precomputed table.

    Processes scalar MSB-first, 4 bits at a time:
    - 252 doublings + up to 64 conditional additions
    - vs 255 doublings + ~128 additions for double-and-add
    """
    var result = ge_neutral()

    # Process 64 nibbles from MSB (nibble 63) to LSB (nibble 0)
    for i in range(63, -1, -1):
        # 4 doublings
        result = ge_double(result)
        result = ge_double(result)
        result = ge_double(result)
        result = ge_double(result)

        # Extract nibble i from little-endian scalar bytes
        var byte_idx = i >> 1
        var nibble: Int
        if i & 1 == 0:
            nibble = Int(scalar[byte_idx]) & 0xF
        else:
            nibble = (Int(scalar[byte_idx]) >> 4) & 0xF

        if nibble != 0:
            result = ge_add(result, table.points[nibble])

    return result


fn ge_scalar_mult(scalar: List[UInt8], base: GePoint) -> GePoint:
    """Scalar multiplication: scalar * base using double-and-add (fallback)."""
    var result = ge_neutral()
    var temp = base

    for i in range(255):
        var byte_idx = i // 8
        var bit_idx = i % 8
        if byte_idx < len(scalar):
            var bit = (Int(scalar[byte_idx]) >> bit_idx) & 1
            if bit == 1:
                result = ge_add(result, temp)
        temp = ge_double(temp)

    return result


fn ge_encode(p: GePoint) -> List[UInt8]:
    """Encode a point as 32 bytes: y-coordinate with x sign bit."""
    var z_inv = fe_invert(p.z)
    var x = fe_mul(p.x, z_inv)
    var y = fe_mul(p.y, z_inv)
    x = fe_carry(x)

    var encoded = fe_to_bytes(y)
    if fe_is_negative(x):
        encoded[31] = encoded[31] | UInt8(0x80)
    return encoded^


# ---------------------------------------------------------------------------
# Key derivation
# ---------------------------------------------------------------------------
fn derive_pubkey(seed: List[UInt8]) -> List[UInt8]:
    """Derive Ed25519 public key from 32-byte seed. Returns 32-byte public key.

    Uses precomputed base point table for fast windowed scalar multiplication.
    """
    var h = sha512_32(seed)

    # Clamp scalar
    var scalar = List[UInt8](capacity=32)
    for i in range(32):
        scalar.append(h[i])
    scalar[0] = scalar[0] & UInt8(248)
    scalar[31] = scalar[31] & UInt8(127)
    scalar[31] = scalar[31] | UInt8(64)

    var table = BasePointTable()
    var pubkey_point = ge_scalar_mult_windowed(scalar, table)

    var result = ge_encode(pubkey_point)
    return result^


fn derive_pubkey_with_table(seed: List[UInt8], table: BasePointTable) -> List[UInt8]:
    """Derive Ed25519 public key using a precomputed base point table.

    For batch processing: compute table once, call this for each seed.
    """
    var h = sha512_32(seed)

    # Clamp scalar
    var scalar = List[UInt8](capacity=32)
    for i in range(32):
        scalar.append(h[i])
    scalar[0] = scalar[0] & UInt8(248)
    scalar[31] = scalar[31] & UInt8(127)
    scalar[31] = scalar[31] | UInt8(64)

    var pubkey_point = ge_scalar_mult_windowed(scalar, table)
    var result = ge_encode(pubkey_point)
    return result^


fn derive_keypair(seed: List[UInt8]) -> List[UInt8]:
    """Derive Ed25519 keypair from 32-byte seed.

    Returns 64-byte keypair: [seed(32) | pubkey(32)]
    This is the format Solana CLI expects.
    """
    var pubkey = derive_pubkey(seed)

    var keypair = List[UInt8](capacity=64)
    for i in range(32):
        keypair.append(seed[i])
    for i in range(32):
        keypair.append(pubkey[i])

    return keypair^


fn derive_keypair_with_table(seed: List[UInt8], table: BasePointTable) -> List[UInt8]:
    """Derive Ed25519 keypair using a precomputed base point table.

    For batch processing: compute table once, call this for each seed.
    """
    var pubkey = derive_pubkey_with_table(seed, table)

    var keypair = List[UInt8](capacity=64)
    for i in range(32):
        keypair.append(seed[i])
    for i in range(32):
        keypair.append(pubkey[i])

    return keypair^
