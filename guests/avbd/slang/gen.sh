#!/bin/bash
# Emits both AVBD kernels from the Lean generator and compiles them to C++ for the guest.
set -e
cd "$(dirname "$0")"
SLANGC=${SLANGC:-slangc}
lake build emit_avbd
mkdir -p out
for k in solve contacts; do
	./.lake/build/bin/emit_avbd $k > out/avbd_$k.slang
	"$SLANGC" out/avbd_$k.slang -target cpp -entry main -stage compute -o ../guest/avbd_$k.cpp
done
