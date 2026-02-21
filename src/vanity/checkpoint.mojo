# =============================================================================
# Checkpoint Save/Load
# =============================================================================
# Stores and resumes the PRNG state so a search can be continued.
# Format: simple text file with key=value pairs.
# =============================================================================

from pathlib import Path


@fieldwise_init
struct Checkpoint(ImplicitlyCopyable):
    var master_key: UInt64
    var next_counter: UInt64
    var matches_found: Int
    var seeds_checked: UInt64


fn checkpoint_save(path: String, cp: Checkpoint) raises:
    """Save checkpoint to a text file."""
    var content = String("")
    content += "master_key=" + _hex64(cp.master_key) + "\n"
    content += "next_counter=" + String(cp.next_counter) + "\n"
    content += "matches_found=" + String(cp.matches_found) + "\n"
    content += "seeds_checked=" + String(cp.seeds_checked) + "\n"
    Path(path).write_text(content)


fn checkpoint_load(path: String) raises -> Checkpoint:
    """Load checkpoint from a text file."""
    var content = Path(path).read_text()

    var master_key: UInt64 = UInt64(0)
    var next_counter: UInt64 = UInt64(0)
    var matches_found: Int = 0
    var seeds_checked: UInt64 = UInt64(0)

    # Parse key=value lines by scanning through bytes
    var line_start = 0
    var content_len = len(content)
    for i in range(content_len + 1):
        var is_newline = False
        if i < content_len:
            is_newline = content[byte=i] == "\n"

        if is_newline or i == content_len:
            if i > line_start:
                var line = content[line_start:i]
                var eq_pos = line.find("=")
                if eq_pos >= 0:
                    var key = line[0:eq_pos]
                    var val = line[eq_pos + 1 : i - line_start]
                    if key == "master_key":
                        master_key = _parse_hex64(String(val))
                    elif key == "next_counter":
                        next_counter = _parse_uint64(String(val))
                    elif key == "matches_found":
                        matches_found = Int(_parse_uint64(String(val)))
                    elif key == "seeds_checked":
                        seeds_checked = _parse_uint64(String(val))
            line_start = i + 1

    return Checkpoint(master_key, next_counter, matches_found, seeds_checked)


fn _hex64(val: UInt64) -> String:
    """Convert UInt64 to hex string."""
    if val == UInt64(0):
        return String("0")
    var hex_chars = String("0123456789abcdef")
    var result = String("")
    var v = val
    while v > UInt64(0):
        var nibble = Int(v & UInt64(0xF))
        result = String(hex_chars[byte=nibble]) + result
        v >>= UInt64(4)
    return result


fn _parse_hex64(s: String) -> UInt64:
    """Parse a hex string to UInt64."""
    var result: UInt64 = UInt64(0)
    var bytes = s.as_bytes()
    for i in range(len(bytes)):
        var b = Int(bytes[i])
        var digit: UInt64 = UInt64(0)
        if b >= 48 and b <= 57:        # '0'-'9'
            digit = UInt64(b - 48)
        elif b >= 97 and b <= 102:      # 'a'-'f'
            digit = UInt64(b - 97 + 10)
        elif b >= 65 and b <= 70:       # 'A'-'F'
            digit = UInt64(b - 65 + 10)
        result = (result << UInt64(4)) | digit
    return result


fn _parse_uint64(s: String) -> UInt64:
    """Parse a decimal string to UInt64."""
    var result: UInt64 = UInt64(0)
    var bytes = s.as_bytes()
    for i in range(len(bytes)):
        var b = Int(bytes[i])
        if b >= 48 and b <= 57:  # '0'-'9'
            result = result * UInt64(10) + UInt64(b - 48)
    return result
