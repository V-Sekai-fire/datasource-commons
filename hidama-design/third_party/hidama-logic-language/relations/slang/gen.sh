#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
# Emits the search kernel from the Lean generator as Slang (runtime/kanren_search.slang, kept in the repository to be
# read) and compiles it to C++ for the runtime (as the AVBD guest does).
set -e
cd "$(dirname "$0")"
SLANGC=${SLANGC:-slangc}
lake build emit_kanren
./.lake/build/bin/emit_kanren > ../runtime/kanren_search.slang
"$SLANGC" ../runtime/kanren_search.slang -target cpp -entry main -stage compute -o ../runtime/kanren_search.cpp
# A portable prelude include (build with -I<slang>/include), and the repository's formatting.
sed -i 's|^#include ".*slang-cpp-prelude.h"|#include "slang-cpp-prelude.h"|' ../runtime/kanren_search.cpp
if command -v "${CLANG_FORMAT:-clang-format}" >/dev/null; then "${CLANG_FORMAT:-clang-format}" -i ../runtime/kanren_search.cpp; fi
