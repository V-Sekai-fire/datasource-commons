#!/usr/bin/env bash
# Build the hidama R1 spike: a freestanding RV64 fixed-point guest + the host harness
# that runs it under libriscv's binary translator (JIT) and checks the suspend/resume
# and determinism contract.
#
#   LIBRISCV_DIR : libriscv source tree (default: $HOME/fire/6-datasource/libriscv)
#   BUILD_DIR    : out-of-source build dir (default: a scratch dir)
#   CC/CXX       : the translator shells out to $CC ("cc" if unset); clang is preferred.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIBRISCV_DIR="${LIBRISCV_DIR:-$HOME/fire/6-datasource/libriscv}"
BUILD_DIR="${BUILD_DIR:-$here/build}"

echo "== guest: cross-compile freestanding RV64 (integer only) =="
clang --target=riscv64-unknown-elf -march=rv64imac -mabi=lp64 \
      -nostdlib -ffreestanding -fno-pic -static -O2 \
      -Wl,--entry=_start -fuse-ld=lld \
      "$here/guest.c" -o "$here/guest.elf"
file "$here/guest.elf"

echo "== host: configure + build against libriscv ($LIBRISCV_DIR) =="
cmake -S "$here" -B "$BUILD_DIR" -G Ninja \
      -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_POLICY_VERSION_MINIMUM=3.5 -Wno-dev \
      -DLIBRISCV_DIR="$LIBRISCV_DIR" >/dev/null
cmake --build "$BUILD_DIR" --target host -j"$(nproc)"

echo "== run =="
CC="${CC:-clang}" "$BUILD_DIR/host" "$here/guest.elf"
