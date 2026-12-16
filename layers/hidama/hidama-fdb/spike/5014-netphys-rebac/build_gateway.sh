#!/usr/bin/env bash
# Build the spike-5014 slice-B gateway: link fz's native WebTransport/QUIC libs + libfdb_c.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
FZ="${FZ_DIR:-/mnt/fire/1-transport/fz}"
LIB="$FZ/build/native-fz"
FDB="${FDB_FORK:-$HOME/fdb-fork}"
c++ -std=c++17 -O2 -o "$HERE/gateway" "$HERE/gateway.cpp" \
  -I"$FZ/src/transport" -I"$FZ/src/ca" -I"$FDB/hdr/usr/include" \
  -Wl,--start-group "$LIB/libfz_quic.a" "$LIB/libfz_ca.a" "$LIB/libfz_mbedtls.a" "$LIB/libfz_picoquic.a" -Wl,--end-group \
  "$FDB/libfdb_c.so" -lpthread -lm -ldl
echo "built $HERE/gateway"
