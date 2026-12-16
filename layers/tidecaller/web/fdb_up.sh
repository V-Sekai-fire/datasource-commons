#!/usr/bin/env bash
# SETUP (not a test): stand up a one-process FoundationDB cluster (memory engine) and configure it, leaving it
# running. The database is created once here, by fdbcli (`configure new single memory`); the test
# (run_fdb_gate.sh) then runs against it without re-provisioning. Prints `CLUSTER_FILE=<path>`. Tear down with
# fdb_down.sh.
#
# Usage:  fdb_up.sh [work-dir]            (default /tmp/tidepool-gate/fdb)
#   FDBSERVER / FDBCLI may override the binaries; by default they are resolved from the flake.
#   FDB_PORT overrides the coordinator port (default 4689).
set -u -o pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"            # layers/tidecaller/web
REPO="$(cd "$HERE/../../.." && pwd)"             # repo root
WORK="${1:-/tmp/tidepool-gate/fdb}"
PORT="${FDB_PORT:-4689}"
CF="$WORK/fdb.cluster"

nf() { nix build --extra-experimental-features 'nix-command flakes' --no-link --print-out-paths "$REPO#$1" 2>/dev/null; }
FDBSERVER="${FDBSERVER:-$(nf fdbserver)/bin/fdbserver}"
FDBCLI="${FDBCLI:-$(nf fdbcli)/bin/fdbcli}"
[ -x "$FDBSERVER" ] || { echo "FDB_UP_FAIL (no fdbserver at $FDBSERVER)"; exit 1; }
[ -x "$FDBCLI" ]    || { echo "FDB_UP_FAIL (no fdbcli at $FDBCLI)"; exit 1; }

rm -rf "$WORK" && mkdir -p "$WORK/data" "$WORK/logs"
# One coordinator = this process. fdbserver rewrites the cluster file once coordination is live.
echo "gate:gate@127.0.0.1:$PORT" > "$CF"
"$FDBSERVER" -p "127.0.0.1:$PORT" -C "$CF" -d "$WORK/data" -L "$WORK/logs" >"$WORK/fdbserver.log" 2>&1 &
PID=$!
echo "$PID" > "$WORK/fdbserver.pid"

# A fresh, unconfigured cluster blocks `status minimal`, so configure directly (fdbcli creates the database),
# retrying until it takes; re-running `configure new` once created prints "already", which ends the loop.
sleep 2
for i in $(seq 1 20); do
	kill -0 "$PID" 2>/dev/null || { echo "FDB_UP_FAIL (fdbserver died)"; tail "$WORK/fdbserver.log"; exit 1; }
	timeout 20 "$FDBCLI" -C "$CF" --exec "configure new single memory" >"$WORK/configure.log" 2>&1
	grep -qiE 'created|already|exists|configured' "$WORK/configure.log" && break
	sleep 2
done
for i in $(seq 1 30); do
	if timeout 6 "$FDBCLI" -C "$CF" --exec "status minimal" 2>/dev/null | grep -qi 'available'; then HEALTHY=1; break; fi
	sleep 1
done
[ -n "${HEALTHY:-}" ] || { echo "FDB_UP_FAIL (cluster not healthy)"; cat "$WORK/configure.log"; timeout 10 "$FDBCLI" -C "$CF" --exec "status" 2>&1 | tail -30; exit 1; }

echo "CLUSTER_FILE=$CF"
echo "FDB_UP_OK (pid=$PID, work=$WORK)"
