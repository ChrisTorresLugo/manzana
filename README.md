# manzana

`manzana` helps you create a Solana wallet address that starts with letters you choose.

Example goal: an address that starts with `AB`.

## Important Safety Note

This tool creates **real private keys**.

- Never share the keypair JSON file with anyone.
- Never post it in chat, screenshots, GitHub, or cloud docs.
- Treat it like a password to your funds.

## What This Project Is

- A command-line app for vanity Solana addresses
- Optimized for Apple Silicon GPUs (M1/M2/M3)
- Usually much faster than CPU-only search

## Before You Start

You need:

1. An Apple Silicon Mac (M1, M2, or M3)
2. Xcode Command Line Tools
3. Pixi
4. Optional: Solana CLI (for validation and benchmark comparison)

Install helpers (copy/paste):

```bash
# 1) Xcode command line tools
xcode-select --install

# 2) Pixi (Homebrew)
brew install pixi

# 3) Solana CLI (optional, for extra checks/benchmarks)
sh -c "$(curl -sSfL https://release.anza.xyz/stable/install)"
```

## 60-Second Quick Start

```bash
# Clone and enter the project
git clone <your-repo-url>
cd manzana

# Build
./build.sh

# Search for one address that starts with AB
./manzana --gpu --prefix AB --count 1
```

If successful, your keypair is saved to:

- `./vanity-keypair.json`

## Common Commands (Copy/Paste)

### Fastest mode (recommended)

```bash
./manzana --gpu --prefix YOURPREFIX --count 1
```

### CPU-only mode (if GPU is unavailable)

```bash
./manzana --cpu --prefix YOURPREFIX --count 1
```

### Find more than one match

```bash
./manzana --gpu --prefix AB --count 3
```

### Stop after a time limit

```bash
./manzana --gpu --prefix AB --count 1 --max-seconds 60
```

### Save to a custom file

```bash
./manzana --gpu --prefix AB --count 1 --output ./my-wallet.json
```

### Resume a long search later

```bash
./manzana --gpu --prefix AB --count 1 --checkpoint ./search.checkpoint
```

### See all options

```bash
./manzana --help
```

## Run All Tests

```bash
./test.sh
```

This will:

1. Build the project
2. Run all test files in `tests/`

You can also run tests through Pixi:

```bash
pixi run test
```

## Check That Your Keypair Is Valid (Solana CLI)

If Solana CLI is installed:

```bash
solana-keygen pubkey ./vanity-keypair.json
solana-keygen verify <PUBKEY_FROM_ABOVE> ./vanity-keypair.json
```

If you see `Success`, the keypair is valid.

## Benchmark: Compare Against Solana CLI Vanity Generator

This repo includes `bench.sh`, which runs a side-by-side comparison with similar settings.

Usage:

```bash
./bench.sh [PREFIX] [COUNT] [THREADS] [RUNS] [BENCH_SECONDS]
```

Defaults:

- `PREFIX=AB`
- `COUNT=1`
- `THREADS=4`
- `RUNS=3`
- `BENCH_SECONDS=8`

Example:

```bash
./bench.sh AB 1 4 3 8
```

What the script reports:

1. Time to find matches for `solana-keygen grind`
2. Time to find matches for `manzana --cpu`
3. Time to find matches for `manzana --gpu`
4. Average latency across runs
5. `manzana` throughput (`keys/sec`) in bench mode

Notes:

- Current `solana-keygen grind` requires `--use-mnemonic`; the script handles that automatically.
- Solana CLI does not provide a direct fixed-duration throughput mode like `manzana --bench`.
- GPU results require a process with Metal device access. Sandboxed terminals may hide Metal devices and force CPU fallback.

### Recent Apple Silicon Results

Measured on an Apple M1 Max with Metal access:

| Scenario | Command | Result |
| --- | --- | --- |
| GPU throughput | `./manzana --bench --gpu --max-seconds 1` | ~2.7M to ~2.8M keys/sec |
| Prefix search | `./manzana --gpu --prefix AB --count 1 --max-seconds 3` | ~0.20s, 524288 keys checked |
| Suffix search | `./manzana --gpu --ends-with AB:1 --max-seconds 3` | ~0.03s to ~0.04s, 65536 keys checked |
| Starts and ends search | `./manzana --gpu --starts-and-ends-with A:B:1 --max-seconds 3` | ~0.04s to ~0.05s, 65536 keys checked |
| CPU throughput | `./manzana --bench --cpu --threads 4 --max-seconds 1` | ~26k to ~36k keys/sec in short local runs |

Exact latency varies by prefix difficulty, current system load, and whether Metal is visible to the process.

## Troubleshooting

### "Metal GPU not available"

Use CPU mode:

```bash
./manzana --cpu --prefix AB --count 1
```

### Build fails during Metal compile

Install Xcode Command Line Tools:

```bash
xcode-select --install
```

### `solana-keygen` not found

Install Solana CLI (optional), or skip comparison benchmarks and use:

```bash
./manzana --bench --gpu --max-seconds 8
```

### Regenerate precomputed kernel tables

If you need to regenerate GPU lookup tables:

```bash
python3 scripts/generate_tables.py
```

This recreates:

- `kernels/base16_precomp.inc`
- `kernels/base58_bounds.inc`

## Project Layout

- `src/` - Mojo application code
- `tests/` - test suite
- `kernels/` - Metal GPU kernel + generated lookup tables
- `scripts/` - helper scripts (including table generation)
- `shim/` - Objective-C bridge to Metal
- `build.sh` - Build script
- `test.sh` - Test runner
- `bench.sh` - Comparison benchmark script

## Cleaning Local Build Files

If you want to remove local binaries and outputs:

```bash
rm -f manzana libmetal_shim.dylib kernels/*.metallib vanity-keypair.json vanity-keypair.json.*
```
