#!/bin/bash
# Spike `weld-hold`: build and run the weld-constraint hold probe on the native Lean engine (oracle path).
set -e
R="$(cd "$(dirname "$0")/../.." && pwd)"
L=${LEAN:-$HOME/.elan/toolchains/leanprover--lean4---v4.34.1}
SLANG_INCLUDE=${SLANG_INCLUDE:-/home/fire/slang/include}
NETPHYS_SOURCE=${NETPHYS_SOURCE:-/mnt/fire/5-repository/datasource-foundationdb-netphys-headers}
W=$(mktemp -d); cp -r "$R/lean/Cube" "$W/Cube"
cp "$R/guest/avbd_host.cpp" "$R/guest/avbd_contacts_host.cpp" "$R/guest/cube_layout.h" "$W/"
cp "$R/guest/avbd_solve.cpp" "$R/guest/avbd_contacts.cpp" "$W/" 2>/dev/null || { echo "run slang/gen.sh first"; exit 1; }
cd "$W"; mkdir -p ir/Cube
for f in avbd_host avbd_contacts_host; do
  clang++ -std=c++17 -O2 -fPIC -mfma -ffp-contract=off -fno-exceptions -fno-rtti \
    -I"$SLANG_INCLUDE" -I"$NETPHYS_SOURCE" -I"$L/include" -c "$f.cpp" -o "$f.o"
done
for m in Cube.Engine Cube.Weld; do f=${m//.//}; LEAN_PATH=ir "$L/bin/lean" -o "ir/$f.olean" -c "ir/$f.c" "$f.lean"; done
"$L/bin/leanc" -O3 -ffp-contract=off -fPIC -o weld ir/Cube/Engine.c ir/Cube/Weld.c avbd_host.o avbd_contacts_host.o
./weld
