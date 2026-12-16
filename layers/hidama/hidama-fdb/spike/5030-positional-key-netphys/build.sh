#!/usr/bin/env bash
# Build the spike-5030 harnesses against the fork libfdb_c. The determinism harness needs no FDB; the
# shard-spread and AOI harnesses link libfdb_c and run against the scratch cluster run.sh brings up.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
FDB="${FDB_FORK:-$HOME/fdb-fork}"
INC="-I$FDB/hdr/usr/include"
LIB=("$FDB/libfdb_c.so" -lpthread -lm -ldl)
g++ -std=c++20 -O2 -Wall -o "$HERE/determinism" "$HERE/determinism.cpp"
g++ -std=c++20 -O0 -Wall -o "$HERE/determinism_O0" "$HERE/determinism.cpp"
g++ -std=c++20 -O2 -Wall $INC -o "$HERE/shard_spread" "$HERE/shard_spread.cpp" "${LIB[@]}"
g++ -std=c++20 -O2 -Wall $INC -o "$HERE/aoi" "$HERE/aoi.cpp" "${LIB[@]}"
echo "built: determinism determinism_O0 shard_spread aoi"
