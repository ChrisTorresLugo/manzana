#!/usr/bin/env bash
# =============================================================================
# Build script for manzana
# =============================================================================
# Requires: pixi (with mojo), Xcode (for Metal/clang)
# Usage: ./build.sh
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

echo "=== Building manzana ==="

# Ensure generated kernel include tables exist.
if [[ ! -f kernels/base16_precomp.inc || ! -f kernels/base58_bounds.inc ]]; then
  echo "[0/3] Generating kernel tables..."
  python3 scripts/generate_tables.py
fi

# 1. Pre-compile Metal kernel (offline -> .metallib)
echo "[1/3] Compiling Metal kernels..."
xcrun -sdk macosx metal -c kernels/vanity.metal -o /tmp/vanity.air -std=metal3.0
xcrun -sdk macosx metallib /tmp/vanity.air -o kernels/vanity.metallib
rm -f /tmp/vanity.air

echo "      -> kernels/vanity.metallib"

# 2. Compile Metal shim (ObjC -> dylib)
echo "[2/3] Compiling Metal shim..."
clang -framework Metal -framework Foundation \
    -shared -O2 \
    -o libmetal_shim.dylib \
    shim/metal_shim.m -I shim/ \
    -Wno-deprecated-declarations

echo "      -> libmetal_shim.dylib"

# 3. Build Mojo binary
echo "[3/3] Building Mojo binary..."
pixi run mojo build src/main.mojo -o manzana

echo "      -> manzana"
echo ""
echo "=== Build complete ==="
echo "Run: ./manzana --help"
