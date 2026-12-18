#!/bin/bash
# The engine for the browser: the Lean engine, both kernels and the Lean runtime as wasm32 with threads (itch.io
# serves the page cross-origin isolated, so SharedArrayBuffer and the sweep pool work). Run from a scratch copy of
# lean/ (cwd), inside `nix shell nixpkgs#emscripten`. TARGET=bench (default) builds the bench for node.
set -e
L=${LEAN:-$HOME/.elan/toolchains/leanprover--lean4---v4.34.1}
G=$(cd "$(dirname "$0")" && pwd)
# The guest runtime's Lean source (patched for LEAN_NO_UV) and its generated headers and Init C, same release.
R=${LEAN_RUNTIME_BUILD:-/home/fire/src/interactor-gnm-guest/build}
LS=$R/_deps/lean4-src/src
SLANG_INCLUDE=${SLANG_INCLUDE:-/home/fire/slang/include}
NETPHYS_SOURCE=${NETPHYS_SOURCE:-/mnt/fire/5-repository/datasource-foundationdb-netphys-headers}
TARGET=${TARGET:-bench}
FLAGS="-O2 -pthread -fwasm-exceptions -ffp-contract=off"
INC="-I$R/lean-gen/include -I$LS/include -I$R/_deps/libuv-src/include"
mkdir -p ir/Cube wasm/rt wasm/init
LEAN_PATH=ir $L/bin/lean -o ir/Cube/Engine.olean -c ir/Cube/Engine.c Cube/Engine.lean
LEAN_PATH=ir $L/bin/lean -o ir/Cube/Bench.olean -c ir/Cube/Bench.c Cube/Bench.lean
LEAN_PATH=ir $L/bin/lean -o ir/Cube/Page.olean -c ir/Cube/Page.c Cube/Page.lean
# The runtime and Init change only with the Lean release: built once into wasm/.
if [ ! -f wasm/libleanrt.a ]; then
	ls $LS/runtime/*.cpp | xargs -P"$(nproc)" -I{} sh -c 'em++ '"$FLAGS"' -std=c++20 -w -DNDEBUG -DLEAN_EXPORTING \
		-DLEAN_MULTI_THREAD -DLEAN_NO_UV -DLEAN_NO_OPENSSL -DLEAN_EMSCRIPTEN -DLEAN_BUILD_TYPE=\"Release\" \
		-I'"$LS"' '"$INC"' -c {} -o wasm/rt/$(basename {} .cpp).o'
	emar rcs wasm/libleanrt.a wasm/rt/*.o
fi
if [ ! -f wasm/libleaninit.a ]; then
	ls $R/lean-gen/init/*.c | xargs -P"$(nproc)" -I{} sh -c 'emcc '"$FLAGS"' -w -DNDEBUG '"$INC"' -c {} -o wasm/init/$(basename {} .c).o'
	emar rcs wasm/libleaninit.a wasm/init/*.o
fi
for f in avbd_host avbd_contacts_host; do
	# Slang's prelude knows no wasm platform; its Linux branch is the one these hosts compile for natively.
	em++ -std=c++17 $FLAGS -include "$G/slang_wasm.h" -DSLANG_PLATFORM -DSLANG_LINUX=1 -fno-rtti -I"$SLANG_INCLUDE" -I"$NETPHYS_SOURCE" $INC -c "$G/$f.cpp" -o "$f.wasm.o"
done
emcc $FLAGS -w $INC -c ir/Cube/Engine.c -o Engine.wasm.o
emcc $FLAGS -c "$G/wasm_shim.c" -o wasm_shim.o
LIBS="avbd_host.wasm.o avbd_contacts_host.wasm.o wasm_shim.o wasm/libleaninit.a wasm/libleanrt.a"
case $TARGET in
	bench) emcc $FLAGS -w $INC -c ir/Cube/Bench.c -o Bench.wasm.o
		em++ $FLAGS Engine.wasm.o Bench.wasm.o $LIBS -sALLOW_MEMORY_GROWTH=1 -sNODERAWFS=1 -sPTHREAD_POOL_SIZE=8 \
		-sSTACK_SIZE=8MB -o bench.js ;;
	# The page module: an ES6 factory exporting page_init and page_tick (guest/page_main.c).
	page) emcc $FLAGS -w $INC -c ir/Cube/Page.c -o Page.wasm.o
		emcc $FLAGS $INC -c "$G/page_main.c" -o page_main.o
		em++ $FLAGS Engine.wasm.o Page.wasm.o page_main.o $LIBS -sALLOW_MEMORY_GROWTH=1 -sPTHREAD_POOL_SIZE=4 \
			-sSTACK_SIZE=8MB -sMODULARIZE=1 -sEXPORT_ES6=1 -sEXPORT_NAME=createCubeEngine \
			-sEXPORTED_FUNCTIONS=_page_init,_page_tick,_malloc,_free -sEXPORTED_RUNTIME_METHODS=HEAPU8,HEAPU32 \
			-o cube-engine.mjs ;;
	# The same page module with a main that hashes 300 ticks, for node; build-native.sh's twin must agree.
	selftest) emcc $FLAGS -w $INC -c ir/Cube/Page.c -o Page.wasm.o
		emcc $FLAGS $INC -DPAGE_SELFTEST -c "$G/page_main.c" -o page_selftest.o
		em++ $FLAGS Engine.wasm.o Page.wasm.o page_selftest.o $LIBS -sALLOW_MEMORY_GROWTH=1 -sNODERAWFS=1 \
			-sPTHREAD_POOL_SIZE=4 -sSTACK_SIZE=8MB -o page_selftest.js ;;
esac
