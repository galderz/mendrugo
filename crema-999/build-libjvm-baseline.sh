#!/usr/bin/env bash
#
# Build baseline libjvm.so without any Quarkus libraries.
#
# This builds the standard Crema libjvm.so using only the jvm-library macro
# with sun.misc preserved. No application jars are included.
#
# Usage:
#   ./build-libjvm-baseline.sh [--debug-symbols]
#
#   --debug-symbols  add -g -H:-DeleteLocalSymbols (DWARF debug info + local
#                    symbols) for profiling. Slower build, larger output.
#
# After building, test with:
#   ./verify-quarkus.sh
#
set -e

# ──────────────────────────────────────────────────────────────────────
# Options
#   --debug-symbols  build with DWARF debug info (-g) and keep local
#                    symbols (-H:-DeleteLocalSymbols), needed for profiling
#                    (perf --call-graph=dwarf, symbolized stacks).
# ──────────────────────────────────────────────────────────────────────
DEBUG_ARGS=()
for arg in "$@"; do
    case "$arg" in
        --debug-symbols) DEBUG_ARGS=(-g -H:-DeleteLocalSymbols) ;;
        -h|--help) sed -n '3,/^set -e$/p' "$0" | sed -e '$d' -e 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown option: $arg (supported: --debug-symbols)" >&2; exit 1 ;;
    esac
done

set -x

source "$(dirname "$0")/build-summary.sh"

${GRAALVM_HOME}/bin/native-image --macro:jvm-library \
    "${DEBUG_ARGS[@]}" \
    -H:Preserve=package=sun.misc \
    2>&1 | print_build_summary
