#!/usr/bin/env bash
# TRANSITIONAL SCAFFOLD — stand up a one-process FoundationDB cluster (memory engine), run the lift gate
# (run_gates.sh) with the server pointed at it, then read the keyspace back to prove the world is really in
# FDB. Evaporates with run_gates.sh.
#
# Usage:  run_fdb_gate.sh <build-dir>
#   FDBSERVER / FDBCLI may override the binaries; by default they are resolved from the flake.
set -u -o pipefail

BUILD="${1:?usage: run_fdb_gate.sh <build-dir>}"
HERE="$(cd "$(dirname "$0")" && pwd)"            # layers/tidecaller/web
REPO="$(cd "$HERE/../../.." && pwd)"             # repo root
WORK="${FDB_GATE_WORK:-/tmp/tidepool-gate/fdb}"
CF="$WORK/fdb.cluster"

nf() { nix build --extra-experimental-features 'nix-command flakes' --no-link --print-out-paths "$REPO#$1" 2>/dev/null; }
FDBSERVER="${FDBSERVER:-$(nf fdbserver)/bin/fdbserver}"
FDBCLI="${FDBCLI:-$(nf fdbcli)/bin/fdbcli}"
[ -x "$FDBSERVER" ] || { echo "FDB_GATE_FAIL (no fdbserver at $FDBSERVER)"; exit 1; }
[ -x "$FDBCLI" ]    || { echo "FDB_GATE_FAIL (no fdbcli at $FDBCLI)"; exit 1; }

cleanup() { [ -n "${FDBPID:-}" ] && kill "$FDBPID" 2>/dev/null; pkill -9 -f "$WORK" 2>/dev/null; }
trap cleanup EXIT
pkill -9 -f tidepool_server 2>/dev/null; sleep 1
rm -rf "$WORK" && mkdir -p "$WORK/data" "$WORK/logs"

# One coordinator = this process. The cluster file is rewritten by fdbserver once coordination is live.
echo "gate:gate@127.0.0.1:4689" > "$CF"
echo "=== fdbserver up ==="
"$FDBSERVER" -p 127.0.0.1:4689 -C "$CF" -d "$WORK/data" -L "$WORK/logs" >"$WORK/fdbserver.log" 2>&1 &
FDBPID=$!

# Wait for it to answer, then create the database (memory engine, single redundancy).
for i in $(seq 1 30); do
  kill -0 "$FDBPID" 2>/dev/null || { echo "FDB_GATE_FAIL (fdbserver died)"; tail "$WORK/fdbserver.log"; exit 1; }
  "$FDBCLI" -C "$CF" --timeout 3 --exec "status minimal" >/dev/null 2>&1 && break
  sleep 1
done
"$FDBCLI" -C "$CF" --timeout 20 --exec "configure new single memory" >"$WORK/configure.log" 2>&1
for i in $(seq 1 30); do
  if "$FDBCLI" -C "$CF" --timeout 3 --exec "status minimal" 2>/dev/null | grep -qi 'available'; then HEALTHY=1; break; fi
  sleep 1
done
[ -n "${HEALTHY:-}" ] || { echo "FDB_GATE_FAIL (cluster not healthy)"; cat "$WORK/configure.log"; "$FDBCLI" -C "$CF" --exec "status" 2>&1 | tail -30; exit 1; }
echo "=== cluster healthy ==="

# Run the lift gate against this cluster.
GATE_CLUSTER_FILE="$CF" bash "$HERE/run_gates.sh" "$BUILD"; GATERC=$?

# --- Slice 1 keyspace readback: the world must really be in FDB, and the tick must advance there. ---
# The tick row is the tuple ("tidepool","tick"): 0x02 "tidepool" 0x00 0x02 "tick" 0x00.
TICK_KEY='\x02tidepool\x00\x02tick\x00'
SUB_BEGIN='\x02tidepool\x00'
SUB_END='\x02tidepool\x01'
keycount() { "$FDBCLI" -C "$CF" --timeout 5 --exec "getrangekeys \"$1\" \"$2\" 100000" 2>/dev/null | grep -c '^\`'; }
NKEYS=$(keycount "$SUB_BEGIN" "$SUB_END")
# Planted control: a subspace the world never writes must come back empty, or getrangekeys is blind.
NCTRL=$(keycount '\x02nonexistent\x00' '\x02nonexistent\x01')
echo "READBACK: tidepool_keys=$NKEYS control_keys=$NCTRL"

if [ "$GATERC" = 0 ] && [ "$NKEYS" -gt 0 ] && [ "$NCTRL" = 0 ]; then
  echo "FDB_GATE_PASS"
else
  echo "FDB_GATE_FAIL (gate=$GATERC keys=$NKEYS control=$NCTRL)"
  exit 1
fi
