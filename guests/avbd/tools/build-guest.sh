#!/bin/sh
# Build cube.elf, the AVBD netphys guest, from this checkout and its pinned siblings.
#   build-guest.sh <riscv64-sysroot> <interactor-lean-guest> <netphys-headers> [build-dir]
# <netphys-headers> holds fdbserver/netphys/NetphysKeys.h (datasource-foundationdb at 2ba4f95d6).
# Needs clang + lld, cmake, ninja, patch, elan (for Lean 4.29.1 in slang/ and 4.34.1 in lean/) and slangc:
# the nix devshell (flake.nix) has all of them.
set -eu
SYSROOT=$(cd "$1" && pwd); LEAN_GUEST=$(cd "$2" && pwd); NETPHYS=$(cd "$3" && pwd)
ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT=${4:-$ROOT/build/rv64}
[ -f "$SYSROOT/toolchain.cmake" ] || { echo "no $SYSROOT/toolchain.cmake"; exit 1; }
[ -f "$LEAN_GUEST/cmake/lean_guest.cmake" ] || { echo "no $LEAN_GUEST/cmake/lean_guest.cmake"; exit 1; }
[ -f "$NETPHYS/fdbserver/netphys/NetphysKeys.h" ] || { echo "no $NETPHYS/fdbserver/netphys/NetphysKeys.h"; exit 1; }
# The kernels: Lean (slang/AvbdSlang) -> Slang -> C++.
(cd "$ROOT/slang" && sh gen.sh)
# lean/'s toolchain, by absolute path: cmake runs lean outside lean/, where elan would pick its default.
TC=$(cat "$ROOT/lean/lean-toolchain")
LEAN=$(cd "$ROOT/lean" && dirname "$(elan which lean)")
"$LEAN/lean" --version | grep -q "${TC#leanprover/lean4:v}" || { echo "lean in $LEAN is not $TC"; exit 1; }
cmake -S "$ROOT/guest" -B "$OUT" -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_TOOLCHAIN_FILE="$SYSROOT/toolchain.cmake" \
  -DLEAN_GUEST_DIR="$LEAN_GUEST" -DNETPHYS_SOURCE="$NETPHYS" \
  -DLEAN_EXE="$LEAN/lean" -DLAKE_EXE="$LEAN/lake"
cmake --build "$OUT" --target cube
echo "built $OUT/cube.elf: $(wc -c < "$OUT/cube.elf") bytes, sha256 $(sha256sum "$OUT/cube.elf" | cut -c1-64)"
