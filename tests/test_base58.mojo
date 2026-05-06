# =============================================================================
# Test: Base58 encoding/decoding
# =============================================================================

from vanity.base58 import (
    encode_base58, decode_base58, check_vanity, check_vanity_with_case,
    is_base58_pattern,
)


fn test_encode_base58() -> Int:
    print("=== test_encode_base58 ===")
    var passed = 0
    var failed = 0

    # Test vector: empty
    var empty = List[UInt8]()
    var r0 = encode_base58(empty)
    if r0 == "":
        passed += 1
    else:
        failed += 1
        print("  FAIL empty: got '" + r0 + "'")

    # Test vector: single zero byte -> "1"
    var one_zero = List[UInt8]()
    one_zero.append(0)
    var r1 = encode_base58(one_zero)
    if r1 == "1":
        passed += 1
    else:
        failed += 1
        print("  FAIL [0x00]: got '" + r1 + "' expected '1'")

    # Test vector: [1] -> "2"
    var one = List[UInt8]()
    one.append(1)
    var r2 = encode_base58(one)
    if r2 == "2":
        passed += 1
    else:
        failed += 1
        print("  FAIL [0x01]: got '" + r2 + "' expected '2'")

    # Test vector: [0, 0, 0, 1] -> "1112"
    var leading_zeros = List[UInt8]()
    leading_zeros.append(0)
    leading_zeros.append(0)
    leading_zeros.append(0)
    leading_zeros.append(1)
    var r3 = encode_base58(leading_zeros)
    if r3 == "1112":
        passed += 1
    else:
        failed += 1
        print("  FAIL [0,0,0,1]: got '" + r3 + "' expected '1112'")

    # Test a known 32-byte pubkey
    # 0x0000...01 (31 zeros + 1) should encode with leading 1s
    var pk = List[UInt8](capacity=32)
    for _ in range(31):
        pk.append(0)
    pk.append(1)
    var r4 = encode_base58(pk)
    # Should start with many 1s
    if r4.startswith("1111"):
        passed += 1
    else:
        failed += 1
        print("  FAIL 31zeros+1: got '" + r4 + "'")

    print("  " + String(passed) + " passed, " + String(failed) + " failed")
    return failed


fn test_decode_base58() -> Int:
    print("=== test_decode_base58 ===")
    var passed = 0
    var failed = 0

    # Roundtrip: encode then decode
    var data = List[UInt8]()
    data.append(0xDE)
    data.append(0xAD)
    data.append(0xBE)
    data.append(0xEF)
    var encoded = encode_base58(data)
    var decoded = decode_base58(encoded)
    if len(decoded) == 4 and decoded[0] == 0xDE and decoded[1] == 0xAD and decoded[2] == 0xBE and decoded[3] == 0xEF:
        passed += 1
    else:
        failed += 1
        print("  FAIL roundtrip: encoded='" + encoded + "' decoded_len=" + String(len(decoded)))

    # Leading zeros roundtrip
    var lz = List[UInt8]()
    lz.append(0)
    lz.append(0)
    lz.append(0xFF)
    var lz_enc = encode_base58(lz)
    var lz_dec = decode_base58(lz_enc)
    if len(lz_dec) == 3 and lz_dec[0] == 0 and lz_dec[1] == 0 and lz_dec[2] == 0xFF:
        passed += 1
    else:
        failed += 1
        print("  FAIL leading zeros: len=" + String(len(lz_dec)))

    print("  " + String(passed) + " passed, " + String(failed) + " failed")
    return failed


fn test_check_vanity() -> Int:
    print("=== test_check_vanity ===")
    var passed = 0
    var failed = 0

    # Prefix match
    if check_vanity(String("ABCxyz"), String("ABC"), String(""), String("")):
        passed += 1
    else:
        failed += 1
        print("  FAIL prefix match")

    # Prefix non-match
    if not check_vanity(String("XBCxyz"), String("ABC"), String(""), String("")):
        passed += 1
    else:
        failed += 1
        print("  FAIL prefix non-match")

    # Contains match
    if check_vanity(String("xxABCxx"), String(""), String("ABC"), String("")):
        passed += 1
    else:
        failed += 1
        print("  FAIL contains match")

    # Suffix match
    if check_vanity(String("xxABC"), String(""), String(""), String("ABC")):
        passed += 1
    else:
        failed += 1
        print("  FAIL suffix match")

    # Combined prefix + suffix
    if check_vanity(String("ABCxxDEF"), String("ABC"), String(""), String("DEF")):
        passed += 1
    else:
        failed += 1
        print("  FAIL combined match")

    # Empty criteria always matches
    if check_vanity(String("anything"), String(""), String(""), String("")):
        passed += 1
    else:
        failed += 1
        print("  FAIL empty criteria")

    print("  " + String(passed) + " passed, " + String(failed) + " failed")
    return failed


fn test_base58_patterns_and_ignore_case() -> Int:
    print("=== test_base58_patterns_and_ignore_case ===")
    var passed = 0
    var failed = 0

    if is_base58_pattern(String("ABxyz19")):
        passed += 1
    else:
        failed += 1
        print("  FAIL valid base58 pattern")

    if not is_base58_pattern(String("0OIl")):
        passed += 1
    else:
        failed += 1
        print("  FAIL invalid base58 pattern")

    if check_vanity_with_case(String("ABcxyz"), String("abC"), String(""), String(""), True):
        passed += 1
    else:
        failed += 1
        print("  FAIL ignore-case prefix")

    if not check_vanity_with_case(String("ABcxyz"), String("abC"), String(""), String(""), False):
        passed += 1
    else:
        failed += 1
        print("  FAIL case-sensitive prefix")

    print("  " + String(passed) + " passed, " + String(failed) + " failed")
    return failed


fn main() raises:
    var total_failed = 0
    total_failed += test_encode_base58()
    total_failed += test_decode_base58()
    total_failed += test_check_vanity()
    total_failed += test_base58_patterns_and_ignore_case()
    if total_failed > 0:
        raise Error("test_base58 failed: " + String(total_failed) + " checks failed")
