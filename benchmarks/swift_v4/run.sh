#!/bin/bash
# Run only with locally authorized copies of the frozen 1.06 inputs.
set -euo pipefail
cd "$(dirname "$0")/../.."
if [[ "$#" != 1 || ! -d "$1" ]]; then
    echo 'Pass an absolute path to the frozen gen_v106 directory' >&2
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
connectors/.venv/bin/python -I -B benchmarks/swift_v4/frozen.py "$1" "$scratch/bin/Dream2Checks"
