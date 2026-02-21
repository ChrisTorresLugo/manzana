#!/usr/bin/env bash
# =============================================================================
# Test runner for manzana
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

./build.sh

TESTS=(
  tests/test_base58.mojo
  tests/test_ed25519_vectors.mojo
  tests/test_e2e.mojo
  tests/test_checkpoint_roundtrip.mojo
  tests/test_philox_consistency.mojo
  tests/test_gpu_correctness.mojo
)

for t in "${TESTS[@]}"; do
  echo
  echo "=== Running $t ==="
  pixi run mojo run -I src "$t"
done

echo
echo "All tests completed"
