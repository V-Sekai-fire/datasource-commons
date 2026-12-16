#!/usr/bin/env bash
# m1_smoke.sh — the M1 smoke / statelessness gate against a real FDB.
#
# write-A (separate process, exits) -> read-B (separate process) -> fdbcli getrange
# shows the subspace/index layout -> confirm A is gone, B still serves.
#
# SAFETY: pass a THROWAWAY cluster only. Never weftspun-fdb (that backs OpenBao).
#
# Usage: m1_smoke.sh <throwaway-cluster-file> [fdbcli-path]
set -euo pipefail

CLUSTER="${1:?usage: m1_smoke.sh <throwaway-cluster-file> [fdbcli]}"
FDBCLI="${2:-/home/fire/fdb-fork/fdbcli.linux.x86_64}"

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"            # <repo>/c
PKG="$HERE/../Hidama/Adapter/Fdb"
LIBDIR="$PKG/.lake/build/lib"
BIN="$(mktemp -d)/m1_smoke"

echo "== building libhidama.so + the C ABI test =="
( cd "$PKG" && PATH="$HOME/.elan/bin:$PATH" lake build libhidama >/dev/null )
cc -I "$HERE" "$HERE/m1_smoke.c" -o "$BIN" -L"$LIBDIR" -lrecordfdb -Wl,-rpath,"$LIBDIR"

echo "== process A: write tuple + index in one txn, then exit =="
"$BIN" write "$CLUSTER" &
A_PID=$!
wait "$A_PID"; A_RC=$?
[ "$A_RC" -eq 0 ] || { echo "GATE FAIL: A write rc=$A_RC"; exit 1; }

echo "== process B: a fresh, independent process reads both back =="
"$BIN" read "$CLUSTER" B || { echo "GATE FAIL: B read mismatch"; exit 1; }

echo "== fdbcli getrange: the subspace / index layout as stored =="
"$FDBCLI" -C "$CLUSTER" --exec 'getrange \x6d\x31\x73\x6d\x6f\x6b\x65\x2f \x6d\x31\x73\x6d\x6f\x6b\x65\x30 25'

echo "== kill A (already exited): confirm it is gone, B still serves =="
if kill -0 "$A_PID" 2>/dev/null; then kill -9 "$A_PID" 2>/dev/null || true; echo "A was killed"; else echo "A[pid $A_PID] already exited (nothing to kill)"; fi
"$BIN" read "$CLUSTER" B-after-A-gone || { echo "GATE FAIL: B read after A gone"; exit 1; }

echo "GATE PASS: write-A / read-B / getrange / kill-A-still-serves"
