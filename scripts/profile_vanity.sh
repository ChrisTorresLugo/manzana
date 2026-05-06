#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

OUT_DIR="${OUT_DIR:-.profile/$(date +%Y%m%d-%H%M%S)}"
THREADS="${THREADS:-4}"
SECONDS="${SECONDS:-3}"
PREFIX="${PREFIX:-AB}"
SUFFIX="${SUFFIX:-AB}"

mkdir -p "$OUT_DIR"

run_case() {
  local name="$1"
  shift

  echo "== $name =="
  /usr/bin/time -p "$@" > "$OUT_DIR/$name.stdout" 2> "$OUT_DIR/$name.stderr" || true
}

run_case cpu-bench ./manzana --bench --cpu --threads "$THREADS" --max-seconds "$SECONDS"
run_case gpu-bench ./manzana --bench --gpu --max-seconds "$SECONDS"
run_case gpu-prefix ./manzana --gpu --prefix "$PREFIX" --count 1 --max-seconds "$SECONDS" --output "$OUT_DIR/gpu-prefix.json"
run_case gpu-suffix ./manzana --gpu --suffix "$SUFFIX" --count 1 --max-seconds "$SECONDS" --output "$OUT_DIR/gpu-suffix.json"
run_case solana-starts solana-keygen grind --use-mnemonic --no-bip39-passphrase --starts-with "${PREFIX}:1" --num-threads "$THREADS" --no-outfile

printf "logs: %s\n" "$OUT_DIR"
