#!/usr/bin/env bash
# =============================================================================
# Benchmark: manzana vs solana-keygen grind
# =============================================================================
# Compares vanity search latency with similar settings:
#   - same prefix
#   - same number of requested matches
#   - same CPU thread count (for CPU tools)
# Also reports sustained throughput from manzana bench mode.
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

PREFIX="${1:-AB}"          # vanity prefix to search for
COUNT="${2:-1}"            # number of matches to find per run
THREADS="${3:-4}"          # CPU threads for solana-keygen and manzana --cpu
RUNS="${4:-3}"             # repeated runs for average latency
BENCH_SECONDS="${5:-8}"    # duration for manzana --bench

MANZANA="./manzana"
SOLANA_KEYGEN="solana-keygen"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

require_binary() {
    if ! command -v "$1" >/dev/null 2>&1; then
        echo "ERROR: '$1' not found in PATH"
        exit 1
    fi
}

now_seconds() {
    python3 - <<'PY'
import time
print(time.time())
PY
}

elapsed_seconds() {
    local start="$1"
    local end="$2"
    python3 - <<PY
start = float("$start")
end = float("$end")
print(f"{end - start:.3f}")
PY
}

average_of_list() {
    if [ "$#" -eq 0 ]; then
        echo "0.000"
        return
    fi
    printf "%s\n" "$@" | awk '{s += $1} END {printf "%.3f", s/NR}'
}

print_header() {
    echo
    echo "============================================================"
    echo "$1"
    echo "============================================================"
}

if [ ! -x "$MANZANA" ]; then
    echo "ERROR: '$MANZANA' not found. Run ./build.sh first."
    exit 1
fi

require_binary "$SOLANA_KEYGEN"
require_binary python3

if ! [[ "$COUNT" =~ ^[0-9]+$ ]] || [ "$COUNT" -lt 1 ]; then
    echo "ERROR: COUNT must be a positive integer"
    exit 1
fi
if ! [[ "$THREADS" =~ ^[0-9]+$ ]] || [ "$THREADS" -lt 1 ]; then
    echo "ERROR: THREADS must be a positive integer"
    exit 1
fi
if ! [[ "$RUNS" =~ ^[0-9]+$ ]] || [ "$RUNS" -lt 1 ]; then
    echo "ERROR: RUNS must be a positive integer"
    exit 1
fi
if ! [[ "$BENCH_SECONDS" =~ ^[0-9]+$ ]] || [ "$BENCH_SECONDS" -lt 1 ]; then
    echo "ERROR: BENCH_SECONDS must be a positive integer"
    exit 1
fi

print_header "Configuration"
echo "Prefix:         $PREFIX"
echo "Matches/run:    $COUNT"
echo "CPU threads:    $THREADS"
echo "Repeated runs:  $RUNS"
echo "Bench seconds:  $BENCH_SECONDS"
echo

echo "solana-keygen:  $(command -v "$SOLANA_KEYGEN")"
echo "manzana:        $MANZANA"

declare -a SOLANA_TIMES=()
declare -a MANZANA_CPU_TIMES=()
declare -a MANZANA_GPU_TIMES=()

print_header "Latency Comparison (same prefix/count settings)"
echo "Solana CLI mode uses --use-mnemonic because current solana-keygen requires it for grind."

for run in $(seq 1 "$RUNS"); do
    echo
    echo "Run $run/$RUNS"

    SOLANA_LOG="$TMP_DIR/solana-$run.log"
    START="$(now_seconds)"
    "$SOLANA_KEYGEN" grind \
        --use-mnemonic \
        --no-bip39-passphrase \
        --starts-with "${PREFIX}:${COUNT}" \
        --num-threads "$THREADS" \
        --no-outfile \
        > "$SOLANA_LOG" 2>&1
    END="$(now_seconds)"
    SOLANA_ELAPSED="$(elapsed_seconds "$START" "$END")"
    SOLANA_TIMES+=("$SOLANA_ELAPSED")
    SOLANA_MATCHES="$(grep -c "Found matching key" "$SOLANA_LOG" || true)"
    echo "  solana-keygen: ${SOLANA_ELAPSED}s (${SOLANA_MATCHES} matches)"

    CPU_LOG="$TMP_DIR/manzana-cpu-$run.log"
    START="$(now_seconds)"
    "$MANZANA" --cpu --prefix "$PREFIX" --count "$COUNT" --threads "$THREADS" \
        --output "$TMP_DIR/manzana-cpu-$run.json" \
        > "$CPU_LOG" 2>&1
    END="$(now_seconds)"
    CPU_ELAPSED="$(elapsed_seconds "$START" "$END")"
    MANZANA_CPU_TIMES+=("$CPU_ELAPSED")
    CPU_MATCHES="$(grep -c "^Match " "$CPU_LOG" || true)"
    echo "  manzana --cpu: ${CPU_ELAPSED}s (${CPU_MATCHES} matches)"

    GPU_LOG="$TMP_DIR/manzana-gpu-$run.log"
    START="$(now_seconds)"
    "$MANZANA" --gpu --prefix "$PREFIX" --count "$COUNT" \
        --output "$TMP_DIR/manzana-gpu-$run.json" \
        > "$GPU_LOG" 2>&1
    END="$(now_seconds)"
    GPU_ELAPSED="$(elapsed_seconds "$START" "$END")"
    MANZANA_GPU_TIMES+=("$GPU_ELAPSED")
    GPU_MATCHES="$(grep -c "^Match " "$GPU_LOG" || true)"
    echo "  manzana --gpu: ${GPU_ELAPSED}s (${GPU_MATCHES} matches)"
done

SOLANA_AVG="$(average_of_list "${SOLANA_TIMES[@]}")"
CPU_AVG="$(average_of_list "${MANZANA_CPU_TIMES[@]}")"
GPU_AVG="$(average_of_list "${MANZANA_GPU_TIMES[@]}")"

print_header "Average Latency"
echo "solana-keygen grind: ${SOLANA_AVG}s"
echo "manzana --cpu:       ${CPU_AVG}s"
echo "manzana --gpu:       ${GPU_AVG}s"

print_header "manzana Throughput (fixed-duration)"
CPU_BENCH_LOG="$TMP_DIR/manzana-bench-cpu.log"
GPU_BENCH_LOG="$TMP_DIR/manzana-bench-gpu.log"

"$MANZANA" --bench --cpu --threads "$THREADS" --max-seconds "$BENCH_SECONDS" \
    > "$CPU_BENCH_LOG" 2>&1
"$MANZANA" --bench --gpu --max-seconds "$BENCH_SECONDS" \
    > "$GPU_BENCH_LOG" 2>&1

CPU_KPS="$(awk -F': *' '/CPU checks\/sec/{print $2; exit}' "$CPU_BENCH_LOG")"
GPU_KPS="$(tr -d '\000' < "$GPU_BENCH_LOG" | awk -F': *' '/Combined keys\/sec/{print $2; exit}')"

echo "manzana CPU throughput: ${CPU_KPS:-N/A} keys/sec"
echo "manzana GPU throughput: ${GPU_KPS:-N/A} keys/sec"

echo
echo "Done. Temporary files were written to: $TMP_DIR (auto-removed on exit)"
