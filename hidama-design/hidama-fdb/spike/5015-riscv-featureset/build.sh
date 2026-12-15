#!/usr/bin/env bash
# RFD66606-5015 — build libriscv (binary translation ON, libtcc OFF, RVV ON) and the host harness.
# Mirrors 5009 but additionally enables the V extension so rv64gcv can be attempted.
#   LIBRISCV_DIR : libriscv source (default: /mnt/fire/6-datasource/libriscv)
# Needs: clang, ld.lld, cmake, ninja.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIBRISCV_DIR="${LIBRISCV_DIR:-/mnt/fire/6-datasource/libriscv}"
work="${BUILD_DIR:-$here/build}"
VLEN_BYTES="${VLEN_BYTES:-32}"   # pinned VLEN: 32 bytes = 256-bit (libriscv's RISCV_EXT_VECTOR)

echo "== libriscv (BT ON, libtcc OFF, RVV ON, VLEN=${VLEN_BYTES}B) =="
cmake -S "$LIBRISCV_DIR/lib" -B "$work/libriscv" -G Ninja -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_POLICY_VERSION_MINIMUM=3.5 -Wno-dev \
      -DRISCV_BINARY_TRANSLATION=ON -DRISCV_LIBTCC=OFF \
      -DRISCV_EXT_V=ON -DRISCV_64I=ON -DRISCV_32I=OFF >/dev/null
cmake --build "$work/libriscv" --target riscv -j"${JOBS:-3}" >/dev/null

echo "== host harness =="
clang++ -std=gnu++20 -O2 -fexceptions -DRISCV_EXT_VECTOR="${VLEN_BYTES}" \
      -I"$LIBRISCV_DIR/lib" -I"$work/libriscv" \
      "$here/host.cpp" "$work/libriscv/libriscv.a" -ldl -lpthread -o "$here/host"
echo "built: $here/host   (libriscv.a: $work/libriscv/libriscv.a)"
