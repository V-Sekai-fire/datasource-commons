#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# build.sh <build-dir> <flowrv-include> <riscv64-gcc> <slang-include>: every program run_tests.sh needs, including the
# planted builds. The runtime includes the KanrenSlang kernel (runtime/kanren_search.cpp), which needs Slang's C++ prelude.
set -eu
B=$1; FLOWRV=$2; RVGCC=$3; SLANG=$4; here=$(cd "$(dirname "$0")/.." && pwd); mkdir -p "$B"
g++ -std=c++17 -O2 -Wall -fno-exceptions -fno-rtti -DVSREL_MAIN "$here/compiler/vsrel.cpp" -o "$B/vsrel_to_json"
g++ -std=c++17 -O2 -Wall "$here/compiler/vkrc.cpp" -o "$B/vkrc"
g++ -std=c++17 -O2 -Wall -DVKRC_PLANT_UNTABLED "$here/compiler/vkrc.cpp" -o "$B/vkrc_untabled"
g++ -std=c++17 -O2 -Wall -DVKRC_PLANT_EMPTY_CHOICE_SUCCEEDS "$here/compiler/vkrc.cpp" -o "$B/vkrc_noguard"
CXXRT="-std=c++17 -O2 -Wall -Wno-unused-function -Wno-unused-variable -Wno-unused-but-set-variable -fno-exceptions -fno-rtti -I$SLANG"
g++ $CXXRT -DVKR_NATIVE "$here/runtime/vkr_runtime.cpp" -o "$B/vkr_native"
g++ $CXXRT -DVKR_NATIVE -DVKR_PLANT_NO_SWAP "$here/runtime/vkr_runtime.cpp" -o "$B/vkr_native_noswap"
g++ $CXXRT -DVKR_NATIVE -DVKR_PLANT_GC_UNRESOLVED "$here/runtime/vkr_runtime.cpp" -o "$B/vkr_native_gcunresolved"
g++ $CXXRT -DVKR_NATIVE -DVKR_PLANT_NO_GC "$here/runtime/vkr_runtime.cpp" -o "$B/vkr_native_nogc"
g++ $CXXRT -DVKR_NATIVE -DVKR_PLANT_ANSWER_NEW "$here/runtime/vkr_runtime.cpp" -o "$B/vkr_native_answernew"
"${RVGCC%gcc}g++" $CXXRT -fno-threadsafe-statics -march=rv64gc -mabi=lp64d -fno-builtin -fno-pie -no-pie \
	-static -nostdlib -ffp-contract=off -fno-stack-protector -o "$B/vkr_guest.elf" "$here/runtime/vkr_runtime.cpp" -lgcc
# vkr_flowrv lives in hidama-flowrv (tools/), beside the include directory passed in.
g++ -std=c++20 -O2 -Wall -I"$FLOWRV" "$FLOWRV/../tools/vkr_flowrv.cpp" -o "$B/vkr_flowrv"
