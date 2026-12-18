#!/bin/bash
# The frontier harness's native bench: the Lean engine plus both kernels, run from a scratch copy of lean/ (cwd).
# -mfma only makes the kernels' explicit fma a hardware instruction; fma is correctly rounded, so the results match
# the software fmaf and the RV64 guest's fmadd.s bit for bit.
set -e
L=${LEAN:-$HOME/.elan/toolchains/leanprover--lean4---v4.34.1}
G=$(cd "$(dirname "$0")" && pwd)
SLANG_INCLUDE=${SLANG_INCLUDE:-/home/fire/slang/include}
# netphysd's headers (NetphysKeys.h morton3D), at fork commit 2ba4f95d6.
NETPHYS_SOURCE=${NETPHYS_SOURCE:-/mnt/fire/5-repository/datasource-foundationdb-netphys-headers}
mkdir -p ir/Cube
LEAN_PATH=ir $L/bin/lean -o ir/Cube/Engine.olean -c ir/Cube/Engine.c Cube/Engine.lean
LEAN_PATH=ir $L/bin/lean -o ir/Cube/Bench.olean -c ir/Cube/Bench.c Cube/Bench.lean
for f in avbd_host avbd_contacts_host; do
	clang++ -std=c++17 -O2 -fPIC -mfma -ffp-contract=off -fno-exceptions -fno-rtti -I"$SLANG_INCLUDE" -I"$NETPHYS_SOURCE" -I$L/include \
		-c "$G/$f.cpp" -o "$f.native.o"
done
$L/bin/leanc -O3 -ffp-contract=off -o bench ir/Cube/Engine.c ir/Cube/Bench.c avbd_host.native.o avbd_contacts_host.native.o
