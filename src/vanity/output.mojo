# =============================================================================
# Output - Keypair file writing
# =============================================================================
# Writes Solana-compatible keypair files as JSON arrays of 64 bytes.
# Sets file permissions to 0600 for security.
# =============================================================================

from pathlib import Path
from ffi import external_call
from memory import UnsafePointer


fn format_keypair_json(keypair: List[UInt8]) -> String:
    """Format a 64-byte keypair as a JSON array (Solana CLI format)."""
    var result = String("[")
    for i in range(len(keypair)):
        if i > 0:
            result += ","
        result += String(Int(keypair[i]))
    result += "]"
    return result


fn write_keypair(path: String, keypair: List[UInt8]) raises:
    """Write a keypair file in Solana-compatible JSON format.

    Sets file permissions to 0600 (owner read/write only).
    """
    var json = format_keypair_json(keypair)
    Path(path).write_text(json + "\n")

    # chmod 0600 via FFI
    var p = path
    _ = external_call["chmod", Int32](p.as_c_string_slice().unsafe_ptr(), UInt16(0o600))
