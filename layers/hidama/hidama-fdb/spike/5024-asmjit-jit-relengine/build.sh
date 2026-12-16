#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>
# SPDX-License-Identifier: MIT
#
# build.sh — fetch + build asmjit (static, pinned) if absent, then build the JIT checker and the
# three-way benchmark with clang. Lightweight: clang + asmjit only, no fdbserver, no FDB, no nix.
set -euo pipefail
cd "$(dirname "$0")"
CXX="${CXX:-clang++}"
STD="-std=c++20 -Wall"
ASMJIT_REV="c5e044a"
AJ=".asmjit"

if [ ! -f "$AJ/build-static/libasmjit.a" ]; then
	echo "fetching asmjit @ $ASMJIT_REV ..."
	rm -rf "$AJ"
	git clone https://github.com/asmjit/asmjit.git "$AJ"
	( cd "$AJ" && git checkout -q "$ASMJIT_REV" )
	cmake -S "$AJ" -B "$AJ/build-static" -DASMJIT_STATIC=ON -DASMJIT_NO_AARCH64=ON \
		-DCMAKE_BUILD_TYPE=Release -DASMJIT_NO_INSTALL=ON >/dev/null
	cmake --build "$AJ/build-static" -j"$(nproc)" >/dev/null
fi
INC="-I$AJ -DASMJIT_STATIC"
LIB="$AJ/build-static/libasmjit.a"

mkdir -p build evidence

# the checker: interpreter + the asmjit JIT backend (jit_emit.cpp) + the runtime primitives (header)
$CXX $STD -O2 $INC jit_emit.cpp check.cpp "$LIB" -o build/check

# the three-way benchmark: interpreter + 5023's clang-LTO AOT baseline + the asmjit JIT. Frame
# pointers kept so bpftrace can unwind the user stack when it samples the running benchmark.
$CXX $STD -O2 -fno-omit-frame-pointer $INC bench.cpp jit_emit.cpp aot5023_impl.cpp "$LIB" -o build/bench

echo "built: $(ls build)"
