# =============================================================================
# SHA-512 Implementation (Pure Mojo)
# =============================================================================
# Standard FIPS 180-4 SHA-512 hash function.
# Used for Ed25519 key derivation (seed -> expanded key).
# =============================================================================


# ---------------------------------------------------------------------------
# SHA-512 round constants: first 80 primes' fractional cube roots
# Stored as InlineArray for O(1) indexed lookup (replaces 80-element if-chain).
# ---------------------------------------------------------------------------
fn _sha512_k() -> InlineArray[UInt64, 80]:
    var k = InlineArray[UInt64, 80](fill=UInt64(0))
    k[0] = UInt64(0x428A2F98D728AE22); k[1] = UInt64(0x7137449123EF65CD)
    k[2] = UInt64(0xB5C0FBCFEC4D3B2F); k[3] = UInt64(0xE9B5DBA58189DBBC)
    k[4] = UInt64(0x3956C25BF348B538); k[5] = UInt64(0x59F111F1B605D019)
    k[6] = UInt64(0x923F82A4AF194F9B); k[7] = UInt64(0xAB1C5ED5DA6D8118)
    k[8] = UInt64(0xD807AA98A3030242); k[9] = UInt64(0x12835B0145706FBE)
    k[10] = UInt64(0x243185BE4EE4B28C); k[11] = UInt64(0x550C7DC3D5FFB4E2)
    k[12] = UInt64(0x72BE5D74F27B896F); k[13] = UInt64(0x80DEB1FE3B1696B1)
    k[14] = UInt64(0x9BDC06A725C71235); k[15] = UInt64(0xC19BF174CF692694)
    k[16] = UInt64(0xE49B69C19EF14AD2); k[17] = UInt64(0xEFBE4786384F25E3)
    k[18] = UInt64(0x0FC19DC68B8CD5B5); k[19] = UInt64(0x240CA1CC77AC9C65)
    k[20] = UInt64(0x2DE92C6F592B0275); k[21] = UInt64(0x4A7484AA6EA6E483)
    k[22] = UInt64(0x5CB0A9DCBD41FBD4); k[23] = UInt64(0x76F988DA831153B5)
    k[24] = UInt64(0x983E5152EE66DFAB); k[25] = UInt64(0xA831C66D2DB43210)
    k[26] = UInt64(0xB00327C898FB213F); k[27] = UInt64(0xBF597FC7BEEF0EE4)
    k[28] = UInt64(0xC6E00BF33DA88FC2); k[29] = UInt64(0xD5A79147930AA725)
    k[30] = UInt64(0x06CA6351E003826F); k[31] = UInt64(0x142929670A0E6E70)
    k[32] = UInt64(0x27B70A8546D22FFC); k[33] = UInt64(0x2E1B21385C26C926)
    k[34] = UInt64(0x4D2C6DFC5AC42AED); k[35] = UInt64(0x53380D139D95B3DF)
    k[36] = UInt64(0x650A73548BAF63DE); k[37] = UInt64(0x766A0ABB3C77B2A8)
    k[38] = UInt64(0x81C2C92E47EDAEE6); k[39] = UInt64(0x92722C851482353B)
    k[40] = UInt64(0xA2BFE8A14CF10364); k[41] = UInt64(0xA81A664BBC423001)
    k[42] = UInt64(0xC24B8B70D0F89791); k[43] = UInt64(0xC76C51A30654BE30)
    k[44] = UInt64(0xD192E819D6EF5218); k[45] = UInt64(0xD69906245565A910)
    k[46] = UInt64(0xF40E35855771202A); k[47] = UInt64(0x106AA07032BBD1B8)
    k[48] = UInt64(0x19A4C116B8D2D0C8); k[49] = UInt64(0x1E376C085141AB53)
    k[50] = UInt64(0x2748774CDF8EEB99); k[51] = UInt64(0x34B0BCB5E19B48A8)
    k[52] = UInt64(0x391C0CB3C5C95A63); k[53] = UInt64(0x4ED8AA4AE3418ACB)
    k[54] = UInt64(0x5B9CCA4F7763E373); k[55] = UInt64(0x682E6FF3D6B2B8A3)
    k[56] = UInt64(0x748F82EE5DEFB2FC); k[57] = UInt64(0x78A5636F43172F60)
    k[58] = UInt64(0x84C87814A1F0AB72); k[59] = UInt64(0x8CC702081A6439EC)
    k[60] = UInt64(0x90BEFFFA23631E28); k[61] = UInt64(0xA4506CEBDE82BDE9)
    k[62] = UInt64(0xBEF9A3F7B2C67915); k[63] = UInt64(0xC67178F2E372532B)
    k[64] = UInt64(0xCA273ECEEA26619C); k[65] = UInt64(0xD186B8C721C0C207)
    k[66] = UInt64(0xEADA7DD6CDE0EB1E); k[67] = UInt64(0xF57D4F7FEE6ED178)
    k[68] = UInt64(0x06F067AA72176FBA); k[69] = UInt64(0x0A637DC5A2C898A6)
    k[70] = UInt64(0x113F9804BEF90DAE); k[71] = UInt64(0x1B710B35131C471B)
    k[72] = UInt64(0x28DB77F523047D84); k[73] = UInt64(0x32CAAB7B40C72493)
    k[74] = UInt64(0x3C9EBE0A15C9BEBC); k[75] = UInt64(0x431D67C49C100D4C)
    k[76] = UInt64(0x4CC5D4BECB3E42B6); k[77] = UInt64(0x597F299CFC657E2A)
    k[78] = UInt64(0x5FCB6FAB3AD6FAEC); k[79] = UInt64(0x6C44198C4A475817)
    return k^


# ---------------------------------------------------------------------------
# SHA-512 helper operations
# ---------------------------------------------------------------------------
@always_inline
fn _rotr(x: UInt64, n: UInt64) -> UInt64:
    return (x >> n) | (x << (UInt64(64) - n))

@always_inline
fn _ch(x: UInt64, y: UInt64, z: UInt64) -> UInt64:
    return (x & y) ^ (~x & z)

@always_inline
fn _maj(x: UInt64, y: UInt64, z: UInt64) -> UInt64:
    return (x & y) ^ (x & z) ^ (y & z)

@always_inline
fn _sigma0(x: UInt64) -> UInt64:
    return _rotr(x, UInt64(28)) ^ _rotr(x, UInt64(34)) ^ _rotr(x, UInt64(39))

@always_inline
fn _sigma1(x: UInt64) -> UInt64:
    return _rotr(x, UInt64(14)) ^ _rotr(x, UInt64(18)) ^ _rotr(x, UInt64(41))

@always_inline
fn _gamma0(x: UInt64) -> UInt64:
    return _rotr(x, UInt64(1)) ^ _rotr(x, UInt64(8)) ^ (x >> UInt64(7))

@always_inline
fn _gamma1(x: UInt64) -> UInt64:
    return _rotr(x, UInt64(19)) ^ _rotr(x, UInt64(61)) ^ (x >> UInt64(6))


# ---------------------------------------------------------------------------
# Big-endian byte helpers
# ---------------------------------------------------------------------------
@always_inline
fn _load_be64(data: List[UInt8], offset: Int) -> UInt64:
    return (
        (UInt64(data[offset]) << UInt64(56))
        | (UInt64(data[offset + 1]) << UInt64(48))
        | (UInt64(data[offset + 2]) << UInt64(40))
        | (UInt64(data[offset + 3]) << UInt64(32))
        | (UInt64(data[offset + 4]) << UInt64(24))
        | (UInt64(data[offset + 5]) << UInt64(16))
        | (UInt64(data[offset + 6]) << UInt64(8))
        | UInt64(data[offset + 7])
    )

fn _store_be64(mut out: List[UInt8], offset: Int, val: UInt64):
    out[offset] = UInt8(val >> UInt64(56))
    out[offset + 1] = UInt8((val >> UInt64(48)) & UInt64(0xFF))
    out[offset + 2] = UInt8((val >> UInt64(40)) & UInt64(0xFF))
    out[offset + 3] = UInt8((val >> UInt64(32)) & UInt64(0xFF))
    out[offset + 4] = UInt8((val >> UInt64(24)) & UInt64(0xFF))
    out[offset + 5] = UInt8((val >> UInt64(16)) & UInt64(0xFF))
    out[offset + 6] = UInt8((val >> UInt64(8)) & UInt64(0xFF))
    out[offset + 7] = UInt8(val & UInt64(0xFF))


# ---------------------------------------------------------------------------
# SHA-512 compression (shared between sha512 and sha512_32)
# ---------------------------------------------------------------------------
@always_inline
fn _sha512_compress(
    h0: UInt64, h1: UInt64, h2: UInt64, h3: UInt64,
    h4: UInt64, h5: UInt64, h6: UInt64, h7: UInt64,
    w: InlineArray[UInt64, 80], k: InlineArray[UInt64, 80],
) -> InlineArray[UInt64, 8]:
    var a = h0
    var b = h1
    var c = h2
    var d = h3
    var e = h4
    var f = h5
    var g = h6
    var h = h7

    for i in range(80):
        var t1 = h + _sigma1(e) + _ch(e, f, g) + k[i] + w[i]
        var t2 = _sigma0(a) + _maj(a, b, c)
        h = g
        g = f
        f = e
        e = d + t1
        d = c
        c = b
        b = a
        a = t1 + t2

    var result = InlineArray[UInt64, 8](fill=UInt64(0))
    result[0] = h0 + a
    result[1] = h1 + b
    result[2] = h2 + c
    result[3] = h3 + d
    result[4] = h4 + e
    result[5] = h5 + f
    result[6] = h6 + g
    result[7] = h7 + h
    return result^


# ---------------------------------------------------------------------------
# SHA-512 public API
# ---------------------------------------------------------------------------
fn sha512(data: List[UInt8]) -> List[UInt8]:
    """Compute SHA-512 hash of input data. Returns 64-byte digest."""
    var msg_len = len(data)
    var bit_len = UInt64(msg_len) * UInt64(8)

    # --- Pad message ---
    var padded = List[UInt8](capacity=msg_len + 256)
    for i in range(msg_len):
        padded.append(data[i])
    padded.append(UInt8(0x80))

    while len(padded) % 128 != 112:
        padded.append(UInt8(0))

    for _ in range(8):
        padded.append(UInt8(0))

    padded.append(UInt8(bit_len >> UInt64(56)))
    padded.append(UInt8((bit_len >> UInt64(48)) & UInt64(0xFF)))
    padded.append(UInt8((bit_len >> UInt64(40)) & UInt64(0xFF)))
    padded.append(UInt8((bit_len >> UInt64(32)) & UInt64(0xFF)))
    padded.append(UInt8((bit_len >> UInt64(24)) & UInt64(0xFF)))
    padded.append(UInt8((bit_len >> UInt64(16)) & UInt64(0xFF)))
    padded.append(UInt8((bit_len >> UInt64(8)) & UInt64(0xFF)))
    padded.append(UInt8(bit_len & UInt64(0xFF)))

    # --- Initial hash values ---
    var h0: UInt64 = UInt64(0x6A09E667F3BCC908)
    var h1: UInt64 = UInt64(0xBB67AE8584CAA73B)
    var h2: UInt64 = UInt64(0x3C6EF372FE94F82B)
    var h3: UInt64 = UInt64(0xA54FF53A5F1D36F1)
    var h4: UInt64 = UInt64(0x510E527FADE682D1)
    var h5: UInt64 = UInt64(0x9B05688C2B3E6C1F)
    var h6: UInt64 = UInt64(0x1F83D9ABFB41BD6B)
    var h7: UInt64 = UInt64(0x5BE0CD19137E2179)

    var k = _sha512_k()

    # --- Process each 128-byte block ---
    var num_blocks = len(padded) // 128
    for block in range(num_blocks):
        var base = block * 128

        # Message schedule W[0..79] on stack (no heap allocation)
        var w = InlineArray[UInt64, 80](fill=UInt64(0))
        for i in range(16):
            w[i] = _load_be64(padded, base + i * 8)
        for i in range(16, 80):
            w[i] = _gamma1(w[i - 2]) + w[i - 7] + _gamma0(w[i - 15]) + w[i - 16]

        var result = _sha512_compress(h0, h1, h2, h3, h4, h5, h6, h7, w, k)
        h0 = result[0]; h1 = result[1]; h2 = result[2]; h3 = result[3]
        h4 = result[4]; h5 = result[5]; h6 = result[6]; h7 = result[7]

    # --- Produce 64-byte digest ---
    var digest = List[UInt8](capacity=64)
    for _ in range(64):
        digest.append(UInt8(0))
    _store_be64(digest, 0, h0)
    _store_be64(digest, 8, h1)
    _store_be64(digest, 16, h2)
    _store_be64(digest, 24, h3)
    _store_be64(digest, 32, h4)
    _store_be64(digest, 40, h5)
    _store_be64(digest, 48, h6)
    _store_be64(digest, 56, h7)

    return digest^


fn sha512_32(data: List[UInt8]) -> List[UInt8]:
    """SHA-512 optimized for exactly 32-byte input (single block, no dynamic padding).

    This is the hot path for Ed25519: sha512(seed) where seed is always 32 bytes.
    Avoids: dynamic padding loop, padded message heap allocation, block loop.
    """
    # For 32-byte input, the padded block is always 128 bytes:
    # bytes 0-31: input, byte 32: 0x80, bytes 33-111: zeros,
    # bytes 112-119: 0 (high 64 bits), bytes 120-127: 256 (bit length)

    # Load first 4 words from input (big-endian)
    var w = InlineArray[UInt64, 80](fill=UInt64(0))
    w[0] = (
        (UInt64(data[0]) << UInt64(56)) | (UInt64(data[1]) << UInt64(48))
        | (UInt64(data[2]) << UInt64(40)) | (UInt64(data[3]) << UInt64(32))
        | (UInt64(data[4]) << UInt64(24)) | (UInt64(data[5]) << UInt64(16))
        | (UInt64(data[6]) << UInt64(8)) | UInt64(data[7])
    )
    w[1] = (
        (UInt64(data[8]) << UInt64(56)) | (UInt64(data[9]) << UInt64(48))
        | (UInt64(data[10]) << UInt64(40)) | (UInt64(data[11]) << UInt64(32))
        | (UInt64(data[12]) << UInt64(24)) | (UInt64(data[13]) << UInt64(16))
        | (UInt64(data[14]) << UInt64(8)) | UInt64(data[15])
    )
    w[2] = (
        (UInt64(data[16]) << UInt64(56)) | (UInt64(data[17]) << UInt64(48))
        | (UInt64(data[18]) << UInt64(40)) | (UInt64(data[19]) << UInt64(32))
        | (UInt64(data[20]) << UInt64(24)) | (UInt64(data[21]) << UInt64(16))
        | (UInt64(data[22]) << UInt64(8)) | UInt64(data[23])
    )
    w[3] = (
        (UInt64(data[24]) << UInt64(56)) | (UInt64(data[25]) << UInt64(48))
        | (UInt64(data[26]) << UInt64(40)) | (UInt64(data[27]) << UInt64(32))
        | (UInt64(data[28]) << UInt64(24)) | (UInt64(data[29]) << UInt64(16))
        | (UInt64(data[30]) << UInt64(8)) | UInt64(data[31])
    )
    # w[4] = 0x80 at byte 32 in big-endian = 0x8000000000000000
    w[4] = UInt64(0x8000000000000000)
    # w[5] through w[14] = 0 (already zero from fill)
    # w[15] = bit length = 32 * 8 = 256
    w[15] = UInt64(256)

    # Extend message schedule
    for i in range(16, 80):
        w[i] = _gamma1(w[i - 2]) + w[i - 7] + _gamma0(w[i - 15]) + w[i - 16]

    # Compress single block
    var k = _sha512_k()
    var result = _sha512_compress(
        UInt64(0x6A09E667F3BCC908), UInt64(0xBB67AE8584CAA73B),
        UInt64(0x3C6EF372FE94F82B), UInt64(0xA54FF53A5F1D36F1),
        UInt64(0x510E527FADE682D1), UInt64(0x9B05688C2B3E6C1F),
        UInt64(0x1F83D9ABFB41BD6B), UInt64(0x5BE0CD19137E2179),
        w, k,
    )

    # Produce 64-byte digest
    var digest = List[UInt8](capacity=64)
    for _ in range(64):
        digest.append(UInt8(0))
    _store_be64(digest, 0, result[0])
    _store_be64(digest, 8, result[1])
    _store_be64(digest, 16, result[2])
    _store_be64(digest, 24, result[3])
    _store_be64(digest, 32, result[4])
    _store_be64(digest, 40, result[5])
    _store_be64(digest, 48, result[6])
    _store_be64(digest, 56, result[7])

    return digest^
