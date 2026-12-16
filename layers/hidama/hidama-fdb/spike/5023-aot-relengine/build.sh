#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>
# SPDX-License-Identifier: MIT
#
# build.sh — regenerate the specialized code, then build the harness with clang -O2 -flto
# (whole-program/LTO across the interpreter and the specialized TU). Also builds the checker at
# -O0/-O1/-O2/-O2-flto for the determinism-across-opt-level proof. No fdbserver, no FDB, no nix.
set -euo pipefail
cd "$(dirname "$0")"
CXX="${CXX:-clang++}"
STD="-std=c++20 -Wall"
LTO="-flto -fuse-ld=lld"
mkdir -p build evidence

python3 -I specialize.py .

# Primary artifacts: -O2 -flto, two TUs (check/bench + the generated specialized TU) fused by LTO.
$CXX $STD -O2 $LTO check.cpp generated.cpp -o build/check
$CXX $STD -O2 $LTO bench.cpp generated.cpp -o build/bench

# Determinism across optimization levels: identical results must survive every opt level + LTO.
$CXX $STD -O0           check.cpp generated.cpp -o build/check_O0
$CXX $STD -O1           check.cpp generated.cpp -o build/check_O1
$CXX $STD -O2           check.cpp generated.cpp -o build/check_O2
$CXX $STD -O2 $LTO      check.cpp generated.cpp -o build/check_O2lto

# Isolate the two gains: two-TU -O2 without LTO (calls stay across the object boundary), and the
# single-TU -O2 ceiling (the specialized functions are already visible to the optimizer).
$CXX $STD -O2                      bench.cpp generated.cpp -o build/bench_noLTO
$CXX $STD -O2 -DAOT_GENERATED_IMPL bench.cpp               -o build/bench_1tu
echo "built: $(ls build)"
