# =============================================================================
# Base58 Encoding (Solana / Bitcoin alphabet)
# =============================================================================
# Alphabet: 123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz
# Note: No 0, O, I, l (zero, uppercase-O, uppercase-I, lowercase-L)
#
# Base58 is case-sensitive. Vanity matching must preserve case.
# =============================================================================

comptime BASE58_ALPHABET = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"


fn _b58_alphabet() -> InlineArray[UInt8, 58]:
    """Base58 alphabet as raw ASCII bytes for fast O(1) lookup."""
    var ab = InlineArray[UInt8, 58](fill=UInt8(0))
    ab[0]=49;ab[1]=50;ab[2]=51;ab[3]=52;ab[4]=53;ab[5]=54;ab[6]=55;ab[7]=56;ab[8]=57
    ab[9]=65;ab[10]=66;ab[11]=67;ab[12]=68;ab[13]=69;ab[14]=70;ab[15]=71;ab[16]=72;ab[17]=74
    ab[18]=75;ab[19]=76;ab[20]=77;ab[21]=78;ab[22]=80;ab[23]=81;ab[24]=82;ab[25]=83;ab[26]=84
    ab[27]=85;ab[28]=86;ab[29]=87;ab[30]=88;ab[31]=89;ab[32]=90
    ab[33]=97;ab[34]=98;ab[35]=99;ab[36]=100;ab[37]=101;ab[38]=102;ab[39]=103;ab[40]=104
    ab[41]=105;ab[42]=106;ab[43]=107;ab[44]=109
    ab[45]=110;ab[46]=111;ab[47]=112;ab[48]=113;ab[49]=114;ab[50]=115;ab[51]=116;ab[52]=117
    ab[53]=118;ab[54]=119;ab[55]=120;ab[56]=121;ab[57]=122
    return ab^


fn _b58_reverse() -> InlineArray[Int8, 128]:
    """Reverse lookup: ASCII byte -> base58 index (or -1 for invalid)."""
    var rv = InlineArray[Int8, 128](fill=Int8(-1))
    var ab = _b58_alphabet()
    for i in range(58):
        rv[Int(ab[i])] = Int8(i)
    return rv^


fn encode_base58(data: List[UInt8]) -> String:
    """Encode a byte array as a base58 string.

    Standard base58 encoding as used by Solana for public key display.
    Handles leading zero bytes by prepending '1' characters.
    Uses List[UInt8] internally to avoid O(n^2) String concatenation.
    """
    var size = len(data)
    if size == 0:
        return String("")

    var alpha = _b58_alphabet()

    # Count leading zeros
    var leading_zeros = 0
    for i in range(size):
        if data[i] == 0:
            leading_zeros += 1
        else:
            break

    # Allocate enough space for the base58 encoding
    var b58_size = size * 138 // 100 + 1
    var b58 = List[UInt8](capacity=b58_size)
    for _ in range(b58_size):
        b58.append(0)

    # Convert from base-256 to base-58 using repeated division
    for i in range(leading_zeros, size):
        var carry = Int(data[i])
        var j = b58_size - 1
        while j >= 0:
            carry += 256 * Int(b58[j])
            b58[j] = UInt8(carry % 58)
            carry = carry // 58
            j -= 1

    # Skip leading zeros in the b58 array
    var start = 0
    while start < b58_size and b58[start] == 0:
        start += 1

    # Build result as List[UInt8] then convert to String once at the end
    var result_len = leading_zeros + (b58_size - start)
    var result_bytes = List[UInt8](capacity=result_len + 1)

    # Leading '1's for leading zero bytes
    for _ in range(leading_zeros):
        result_bytes.append(UInt8(49))  # '1' = ASCII 49

    # Map remaining digits through the alphabet
    for i in range(start, b58_size):
        result_bytes.append(alpha[Int(b58[i])])

    return String(unsafe_from_utf8=result_bytes^)


fn encode_base58_check_prefix(data: List[UInt8], prefix: String) -> String:
    """Encode base58, returning empty string early if prefix doesn't match.

    For prefix-only vanity searches. Avoids building the full string
    for the ~99%+ of keys that don't match.
    """
    var size = len(data)
    if size == 0:
        return String("")

    var prefix_len = len(prefix)
    if prefix_len == 0:
        return encode_base58(data)

    var alpha = _b58_alphabet()
    var prefix_bytes = prefix.as_bytes()

    # Count leading zeros
    var leading_zeros = 0
    for i in range(size):
        if data[i] == 0:
            leading_zeros += 1
        else:
            break

    # Quick reject: if prefix needs more '1's than we have leading zeros
    for i in range(min(prefix_len, leading_zeros)):
        if prefix_bytes[i] != UInt8(49):  # '1'
            return String("")

    # Do full base-256 to base-58 conversion
    var b58_size = size * 138 // 100 + 1
    var b58 = List[UInt8](capacity=b58_size)
    for _ in range(b58_size):
        b58.append(0)

    for i in range(leading_zeros, size):
        var carry = Int(data[i])
        var j = b58_size - 1
        while j >= 0:
            carry += 256 * Int(b58[j])
            b58[j] = UInt8(carry % 58)
            carry = carry // 58
            j -= 1

    var start = 0
    while start < b58_size and b58[start] == 0:
        start += 1

    # Check prefix characters against the encoded digits
    var out_pos = 0
    var b58_pos = start

    # Check leading '1' characters
    while out_pos < leading_zeros and out_pos < prefix_len:
        if prefix_bytes[out_pos] != UInt8(49):  # '1'
            return String("")
        out_pos += 1

    # Check base58-encoded characters
    while out_pos < prefix_len and b58_pos < b58_size:
        if alpha[Int(b58[b58_pos])] != prefix_bytes[out_pos]:
            return String("")
        out_pos += 1
        b58_pos += 1

    if out_pos < prefix_len:
        return String("")

    # Prefix matches! Build full result string
    var result_len = leading_zeros + (b58_size - start)
    var result_bytes = List[UInt8](capacity=result_len + 1)
    for _ in range(leading_zeros):
        result_bytes.append(UInt8(49))
    for i in range(start, b58_size):
        result_bytes.append(alpha[Int(b58[i])])
    return String(unsafe_from_utf8=result_bytes^)


fn decode_base58(s: String) -> List[UInt8]:
    """Decode a base58 string to bytes. Used for testing/validation."""
    var result = List[UInt8]()

    if len(s) == 0:
        return result^

    var rv = _b58_reverse()
    var s_bytes = s.as_bytes()

    # Count leading '1's (represent zero bytes)
    var leading_ones = 0
    for i in range(len(s)):
        if s_bytes[i] == UInt8(49):  # '1'
            leading_ones += 1
        else:
            break

    # Allocate working space
    var b256_size = len(s) * 733 // 1000 + 1
    var b256 = List[UInt8](capacity=b256_size)
    for _ in range(b256_size):
        b256.append(0)

    # Convert from base-58 to base-256
    for i in range(len(s)):
        var byte_val = s_bytes[i]
        if Int(byte_val) >= 128:
            return result^  # Invalid character
        var val = Int(rv[Int(byte_val)])
        if val < 0:
            return result^  # Invalid character

        var carry = val
        var j = b256_size - 1
        while j >= 0:
            carry += 58 * Int(b256[j])
            b256[j] = UInt8(carry % 256)
            carry = carry // 256
            j -= 1

    # Skip leading zeros in b256
    var start = 0
    while start < b256_size and b256[start] == 0:
        start += 1

    # Build result
    for _ in range(leading_ones):
        result.append(0)
    for i in range(start, b256_size):
        result.append(b256[i])

    return result^


fn _base58_char_value(ch: StringSlice) -> Int:
    """Map a base58 character to its numeric value (0-57). Returns -1 for invalid."""
    for i in range(58):
        if BASE58_ALPHABET[i] == ch:
            return i
    return -1


fn check_vanity(
    pubkey_b58: String,
    prefix: String,
    contains: String,
    suffix: String,
) -> Bool:
    """Check if a base58-encoded public key matches vanity criteria.

    All non-empty criteria must match for the key to be accepted.
    Uses String.startswith, String.endswith, and String.find for matching.
    """
    if len(prefix) > 0:
        if not pubkey_b58.startswith(prefix):
            return False

    if len(suffix) > 0:
        if not pubkey_b58.endswith(suffix):
            return False

    if len(contains) > 0:
        if pubkey_b58.find(contains) < 0:
            return False

    return True


fn to_ascii_lower(s: String) -> String:
    """Lowercase ASCII letters in a string."""
    var bytes = s.as_bytes()
    var out = List[UInt8](capacity=len(bytes))
    for i in range(len(bytes)):
        var b = bytes[i]
        if b >= UInt8(65) and b <= UInt8(90):
            out.append(b + UInt8(32))
        else:
            out.append(b)
    return String(unsafe_from_utf8=out^)


fn check_vanity_with_case(
    pubkey_b58: String,
    prefix: String,
    contains: String,
    suffix: String,
    ignore_case: Bool,
) -> Bool:
    """Check vanity criteria with optional ASCII case folding."""
    if not ignore_case:
        return check_vanity(pubkey_b58, prefix, contains, suffix)

    return check_vanity(
        to_ascii_lower(pubkey_b58),
        to_ascii_lower(prefix),
        to_ascii_lower(contains),
        to_ascii_lower(suffix),
    )


fn is_base58_pattern(s: String) -> Bool:
    """Return true if every byte in s is in the Solana/Base58 alphabet."""
    var rv = _b58_reverse()
    var bytes = s.as_bytes()
    for i in range(len(bytes)):
        var b = bytes[i]
        if Int(b) >= 128:
            return False
        if Int(rv[Int(b)]) < 0:
            return False
    return True
