#!/usr/bin/env python3
"""Generate Metal include tables for manzana.

Outputs:
  - kernels/base16_precomp.inc
  - kernels/base58_bounds.inc
"""

from __future__ import annotations

import argparse
from pathlib import Path

P = 2**255 - 19
MAX_U256 = 2**256 - 1


def inv(x: int) -> int:
    return pow(x, P - 2, P)


D = (-121665 * inv(121666)) % P
D2 = (2 * D) % P

BASE_X_LIMBS = [
    1738742601995546,
    1146398526822698,
    2070867633025821,
    562264141797630,
    587772402128613,
]
BASE_Y_LIMBS = [
    1801439850948184,
    1351079888211148,
    450359962737049,
    900719925474099,
    1801439850948198,
]


def limbs_to_int(limbs: list[int]) -> int:
    return sum(limbs[i] << (51 * i) for i in range(5))


def int_to_limbs_51(v: int) -> list[int]:
    mask = (1 << 51) - 1
    return [(v >> (51 * i)) & mask for i in range(5)]


ID = (0, 1)


def ed_add(p1: tuple[int, int], p2: tuple[int, int]) -> tuple[int, int]:
    if p1 == ID:
        return p2
    if p2 == ID:
        return p1

    x1, y1 = p1
    x2, y2 = p2

    x1x2 = (x1 * x2) % P
    y1y2 = (y1 * y2) % P
    dxxyy = (D * x1x2 * y1y2) % P

    x_num = (x1 * y2 + y1 * x2) % P
    y_num = (y1y2 + x1x2) % P

    x_den = (1 + dxxyy) % P
    y_den = (1 - dxxyy) % P

    return (x_num * inv(x_den)) % P, (y_num * inv(y_den)) % P


def ed_double(p: tuple[int, int]) -> tuple[int, int]:
    return ed_add(p, p)


def generate_base16_precomp(out_path: Path) -> None:
    """Generate fixed-base mixed-add precompute table."""
    bx = limbs_to_int(BASE_X_LIMBS)
    by = limbs_to_int(BASE_Y_LIMBS)

    base_w = (bx, by)
    rows: list[list[tuple[list[int], list[int], list[int]]]] = []

    for _w in range(64):
        row: list[tuple[list[int], list[int], list[int]]] = []
        p = ID
        for _n in range(16):
            x, y = p
            ypx = int_to_limbs_51((y + x) % P)
            ymx = int_to_limbs_51((y - x) % P)
            xy2d = int_to_limbs_51((x * y * D2) % P)
            row.append((ypx, ymx, xy2d))
            p = ed_add(p, base_w)
        rows.append(row)

        for _ in range(4):
            base_w = ed_double(base_w)

    lines: list[str] = []
    lines.append("// Auto-generated Ed25519 mixed-add precompute table")
    lines.append("// For window w in [0,63], digit n in [0,15]: n * (16^w) * B")
    lines.append("// Stored as (y+x), (y-x), (2*d*x*y) in 5x51 limbs.")

    def emit(name: str, selector: int) -> None:
        lines.append(f"constant ulong {name}[64][16][5] = {{")
        for w, row in enumerate(rows):
            lines.append("    {")
            for n, triple in enumerate(row):
                arr = triple[selector]
                values = ", ".join(f"{v}UL" for v in arr)
                comma = "," if n < 15 else ""
                lines.append(f"        {{{values}}}{comma}")
            comma = "," if w < 63 else ""
            lines.append(f"    }}{comma}")
        lines.append("};")
        lines.append("")

    emit("BASEWIN_YPX", 0)
    emit("BASEWIN_YMX", 1)
    emit("BASEWIN_XY2D", 2)

    out_path.write_text("\n".join(lines).rstrip() + "\n", encoding="utf-8")


def to_be32(n: int) -> list[int]:
    return list(n.to_bytes(32, "big"))


def generate_base58_bounds(out_path: Path) -> None:
    """Generate first-character numeric bounds for Base58 fast reject."""
    pow43 = 58**43

    low_rows: list[list[int]] = []
    high_rows: list[list[int]] = []
    valid_flags: list[int] = []

    for d in range(58):
        lo = d * pow43
        hi = (d + 1) * pow43 - 1

        if lo > MAX_U256:
            valid_flags.append(0)
            lo = MAX_U256
            hi = MAX_U256
        else:
            valid_flags.append(1)
            if hi > MAX_U256:
                hi = MAX_U256

        low_rows.append(to_be32(lo))
        high_rows.append(to_be32(hi))

    lines: list[str] = []
    lines.append("// Auto-generated bounds for first Base58 character on 44-char encodings")
    lines.append("// Value range: [d*58^43, (d+1)*58^43-1], intersected with [0, 2^256-1].")

    lines.append("constant uint8_t B58_POW43_BE[32] = {")
    lines.append("    " + ", ".join(str(x) for x in to_be32(pow43)))
    lines.append("};")
    lines.append("")

    lines.append("constant uint8_t B58_FIRST_VALID[58] = {")
    lines.append("    " + ", ".join(str(x) for x in valid_flags))
    lines.append("};")
    lines.append("")

    lines.append("constant uint8_t B58_FIRST_LOW_BE[58][32] = {")
    for i, row in enumerate(low_rows):
        comma = "," if i < 57 else ""
        lines.append("    {" + ", ".join(str(x) for x in row) + "}" + comma)
    lines.append("};")
    lines.append("")

    lines.append("constant uint8_t B58_FIRST_HIGH_BE[58][32] = {")
    for i, row in enumerate(high_rows):
        comma = "," if i < 57 else ""
        lines.append("    {" + ", ".join(str(x) for x in row) + "}" + comma)
    lines.append("};")
    lines.append("")

    lines.append("inline int b58_ascii_to_digit(uint8_t c) {")
    lines.append("    if (c >= 49 && c <= 57) return int(c - 49);")
    lines.append("    if (c >= 65 && c <= 72) return int(9 + (c - 65));")
    lines.append("    if (c >= 74 && c <= 78) return int(17 + (c - 74));")
    lines.append("    if (c >= 80 && c <= 90) return int(22 + (c - 80));")
    lines.append("    if (c >= 97 && c <= 104) return int(33 + (c - 97));")
    lines.append("    if (c >= 105 && c <= 107) return int(41 + (c - 105));")
    lines.append("    if (c == 109) return 44;               // m")
    lines.append("    if (c == 110) return 45;               // n")
    lines.append("    if (c >= 112 && c <= 122) return int(46 + (c - 112));  // p..z")
    lines.append("    return -1;")
    lines.append("}")

    out_path.write_text("\n".join(lines).rstrip() + "\n", encoding="utf-8")


def main() -> None:
    parser = argparse.ArgumentParser(description="Generate manzana kernel include tables")
    parser.add_argument(
        "--only",
        choices=["base16", "base58", "all"],
        default="all",
        help="Which table(s) to generate",
    )
    args = parser.parse_args()

    repo_root = Path(__file__).resolve().parents[1]
    kernels = repo_root / "kernels"
    kernels.mkdir(parents=True, exist_ok=True)

    if args.only in {"base16", "all"}:
        out = kernels / "base16_precomp.inc"
        generate_base16_precomp(out)
        print(f"wrote {out}")

    if args.only in {"base58", "all"}:
        out = kernels / "base58_bounds.inc"
        generate_base58_bounds(out)
        print(f"wrote {out}")


if __name__ == "__main__":
    main()
