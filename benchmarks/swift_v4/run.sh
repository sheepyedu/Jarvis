#!/bin/bash
# No corpus is required for the synthetic tests.
set -euo pipefail
cd "$(dirname "$0")/../.."
if (( $# > 1 )) || { (( $# == 1 )) && [[ "$1" != /* || ! -d "$1" ]]; }; then
    echo 'Usage: bash benchmarks/swift_v4/run.sh [/absolute/path/to/gen_v106]' >&2
    exit 2
fi
umask 077
scratch=$(mktemp -d "${TMPDIR:-/tmp}/SwiftV4.Bench.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
mkdir -p "$scratch/home" "$scratch/tmp" "$scratch/bin"
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/"
export SWIFT_MODULECACHE_PATH="$scratch/modules" CLANG_MODULE_CACHE_PATH="$scratch/modules"
export JARVIS_TEST_COPY="$scratch/bin" PYTHONDONTWRITEBYTECODE=1
bash macOS/Tools/check-dream2.sh
connectors/.venv/bin/python -I -B benchmarks/swift_v4/stress.py "$scratch/bin/Dream2Checks"
if (( $# == 1 )); then
    connectors/.venv/bin/python -I -B benchmarks/swift_v4/frozen.py "$1" "$scratch/bin/Dream2Checks"
fi
