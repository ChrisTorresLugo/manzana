# =============================================================================
# Test: Ed25519 key derivation against known vectors
# =============================================================================

from vanity.ed25519 import derive_pubkey, derive_keypair
from vanity.base58 import encode_base58

fn _hex_byte(val: UInt8) -> String:
    var hex_chars = String("0123456789abcdef")
    return String(hex_chars[byte=Int(val) >> 4]) + String(hex_chars[byte=Int(val) & 0xF])

fn _hex_bytes(data: List[UInt8]) -> String:
    var result = String("")
    for i in range(len(data)):
        result += _hex_byte(data[i])
    return result

fn _make_seed(b0: UInt8, b1: UInt8, b2: UInt8, b3: UInt8,
              b4: UInt8, b5: UInt8, b6: UInt8, b7: UInt8,
              b8: UInt8, b9: UInt8, b10: UInt8, b11: UInt8,
              b12: UInt8, b13: UInt8, b14: UInt8, b15: UInt8,
              b16: UInt8, b17: UInt8, b18: UInt8, b19: UInt8,
              b20: UInt8, b21: UInt8, b22: UInt8, b23: UInt8,
              b24: UInt8, b25: UInt8, b26: UInt8, b27: UInt8,
              b28: UInt8, b29: UInt8, b30: UInt8, b31: UInt8) -> List[UInt8]:
    var s = List[UInt8](capacity=32)
    s.append(b0); s.append(b1); s.append(b2); s.append(b3)
    s.append(b4); s.append(b5); s.append(b6); s.append(b7)
    s.append(b8); s.append(b9); s.append(b10); s.append(b11)
    s.append(b12); s.append(b13); s.append(b14); s.append(b15)
    s.append(b16); s.append(b17); s.append(b18); s.append(b19)
    s.append(b20); s.append(b21); s.append(b22); s.append(b23)
    s.append(b24); s.append(b25); s.append(b26); s.append(b27)
    s.append(b28); s.append(b29); s.append(b30); s.append(b31)
    return s^


fn test_ed25519_vector_2() -> Int:
    """RFC 8032 Test Vector 2."""
    print("=== Ed25519 Test Vector 2 ===")
    # Seed: 4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb
    # Expected pubkey: 3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c
    var seed = _make_seed(
        0x4c, 0xcd, 0x08, 0x9b, 0x28, 0xff, 0x96, 0xda,
        0x9d, 0xb6, 0xc3, 0x46, 0xec, 0x11, 0x4e, 0x0f,
        0x5b, 0x8a, 0x31, 0x9f, 0x35, 0xab, 0xa6, 0x24,
        0xda, 0x8c, 0xf6, 0xed, 0x4f, 0xb8, 0xa6, 0xfb,
    )
    var pubkey = derive_pubkey(seed)
    var pk_hex = _hex_bytes(pubkey)
    var expected = "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c"

    if pk_hex == expected:
        print("  PASS")
        return 0
    else:
        print("  FAIL")
        print("  Got:      " + pk_hex)
        print("  Expected: " + expected)
        return 1


fn test_ed25519_vector_3() -> Int:
    """RFC 8032 Test Vector 3."""
    print("=== Ed25519 Test Vector 3 ===")
    # Seed: c5aa8df43f9f837bedb7442f31dcb7b166d38535076f094b85ce3a2e0b4458f7
    # Expected pubkey: fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025
    var seed = _make_seed(
        0xc5, 0xaa, 0x8d, 0xf4, 0x3f, 0x9f, 0x83, 0x7b,
        0xed, 0xb7, 0x44, 0x2f, 0x31, 0xdc, 0xb7, 0xb1,
        0x66, 0xd3, 0x85, 0x35, 0x07, 0x6f, 0x09, 0x4b,
        0x85, 0xce, 0x3a, 0x2e, 0x0b, 0x44, 0x58, 0xf7,
    )
    var pubkey = derive_pubkey(seed)
    var pk_hex = _hex_bytes(pubkey)
    var expected = "fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025"

    if pk_hex == expected:
        print("  PASS")
        return 0
    else:
        print("  FAIL")
        print("  Got:      " + pk_hex)
        print("  Expected: " + expected)
        return 1


fn test_keypair_format() -> Int:
    """Verify keypair is [seed(32) | pubkey(32)] = 64 bytes."""
    print("=== Keypair Format ===")
    var seed = _make_seed(
        0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08,
        0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x0e, 0x0f, 0x10,
        0x11, 0x12, 0x13, 0x14, 0x15, 0x16, 0x17, 0x18,
        0x19, 0x1a, 0x1b, 0x1c, 0x1d, 0x1e, 0x1f, 0x20,
    )
    var keypair = derive_keypair(seed)

    var passed = 0
    var failed = 0

    # Length should be 64
    if len(keypair) == 64:
        passed += 1
    else:
        failed += 1
        print("  FAIL length: " + String(len(keypair)))

    # First 32 bytes should be the seed
    var seed_ok = True
    for i in range(32):
        if keypair[i] != seed[i]:
            seed_ok = False
    if seed_ok:
        passed += 1
    else:
        failed += 1
        print("  FAIL seed portion mismatch")

    # Last 32 bytes should be the pubkey
    var pubkey = derive_pubkey(seed)
    var pk_ok = True
    for i in range(32):
        if keypair[32 + i] != pubkey[i]:
            pk_ok = False
    if pk_ok:
        passed += 1
    else:
        failed += 1
        print("  FAIL pubkey portion mismatch")

    # Pubkey should encode to a valid base58 string (32-44 chars)
    var b58 = encode_base58(pubkey)
    if len(b58) >= 32 and len(b58) <= 44:
        passed += 1
    else:
        failed += 1
        print("  FAIL base58 length: " + String(len(b58)))

    print("  " + String(passed) + " passed, " + String(failed) + " failed")
    return failed


fn main() raises:
    var total_failed = 0
    total_failed += test_ed25519_vector_2()
    total_failed += test_ed25519_vector_3()
    total_failed += test_keypair_format()
    if total_failed > 0:
        raise Error("test_ed25519_vectors failed: " + String(total_failed) + " checks failed")
