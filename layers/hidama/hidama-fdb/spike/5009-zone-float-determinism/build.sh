#!/usr/bin/env bash
# RFD66606-5009 — is a hardware-float zone guest deterministic interp-vs-JIT under libriscv?
# Builds libriscv with binary translation and libtcc OFF (the clang -> .so JIT the design prefers,
# and the one SELinux does not block), cross-compiles a hardware-float (rv64gc/lp64d) double-math
# zone guest, and runs it under the interpreter and the JIT, asserting a bit-identical result.
#   LIBRISCV_DIR : libriscv source (default: $HOME/fire/6-datasource/libriscv)
# Needs: clang (RV64 cross-compile + the JIT's $CC), ld.lld, cmake, ninja.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIBRISCV_DIR="${LIBRISCV_DIR:-$HOME/fire/6-datasource/libriscv}"
work="${BUILD_DIR:-$here/build}"

echo "== libriscv (binary translation ON, libtcc OFF -> emit-C -> clang -> .so -> dlopen) =="
cmake -S "$LIBRISCV_DIR" -B "$work/libriscv" -G Ninja -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_POLICY_VERSION_MINIMUM=3.5 -Wno-dev \
      -DRISCV_BINARY_TRANSLATION=ON -DRISCV_LIBTCC=OFF -DRISCV_64I=ON -DRISCV_32I=OFF >/dev/null
cmake --build "$work/libriscv" --target riscv -j"$(nproc)" >/dev/null

echo "== guest: HARDWARE float (rv64gc / lp64d, F/D opcodes, self-contained) =="
clang --target=riscv64-unknown-elf -march=rv64gc -mabi=lp64d \
      -nostdlib -ffreestanding -fno-pic -static -O2 \
      -Wl,--entry=_start -fuse-ld=lld "$here/zone_guest.c" -o "$here/zone_guest.elf"
echo "F/D opcodes in guest (expect >0): $(llvm-objdump -d "$here/zone_guest.elf" | grep -cE '\bf(add|mul|div|cvt)\.')"

echo "== host =="
clang++ -std=gnu++20 -O2 -fexceptions -I"$LIBRISCV_DIR/lib" -I"$work/libriscv/lib" \
      "$here/host.cpp" "$work/libriscv/lib/libriscv.a" -ldl -lpthread -o "$here/host"

echo "== run (interpreter vs clang-.so JIT) =="
CC="${CC:-clang}" "$here/host" "$here/zone_guest.elf"
