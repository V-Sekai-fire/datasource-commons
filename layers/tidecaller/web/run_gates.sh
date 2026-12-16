#!/usr/bin/env bash
# TRANSITIONAL SCAFFOLD — the per-lift gate for tidepool-fire, built to evaporate with serve.py/browser_gate.py.
#
# Rebuilds the server+bot (the lift must not pass on stale binaries), then runs both gates the lift must
# re-clear: the referee bot (exit 0, no SevError) and the real-browser playthrough (join -> see -> MOVE,
# ~20 TICK_END/s). Prints LIFT_GATE_PASS only when every part is green.
#
# Usage:  run_gates.sh <build-dir>
#   <build-dir> is a cmake/ninja build of layers/tidecaller already configured against .#fdb-runtime
#   (one-time: nix develop .#default --command cmake -G Ninja -S layers/tidecaller -B <build-dir>).
set -u -o pipefail

BUILD="${1:?usage: run_gates.sh <build-dir>}"
HERE="$(cd "$(dirname "$0")" && pwd)"                 # layers/tidecaller/web
TC="$(cd "$HERE/.." && pwd)"                          # layers/tidecaller
REPO="$(cd "$TC/../.." && pwd)"                       # repo root
TR="${GATE_TRACE_DIR:-/tmp/tidepool-gate}"
SHOT="${GATE_SHOT:-$TR/gate_shot.png}"

pkill -9 -f tidepool_server 2>/dev/null; pkill -9 -f 'web/serve.py' 2>/dev/null; pkill -9 -f geckodriver 2>/dev/null; sleep 2
rm -rf "$TR/g" && mkdir -p "$TR/g/srv" "$TR/g/bot" "$TR/g/srv2"

# Rebuild with the flake's gcc 16 (FdbRuntimeConfig.cmake pins 16.2.0; the system g++ fails the version check).
echo "=== rebuild ==="
if ! nix develop --extra-experimental-features 'nix-command flakes' "$REPO#default" --command bash -c "ninja -C '$BUILD'"; then
  echo "LIFT_GATE_FAIL (build failed)"; exit 1
fi
[ -x "$BUILD/tidepool_server" ] && [ -x "$BUILD/tidepool_bot" ] || { echo "LIFT_GATE_FAIL (binaries missing)"; exit 1; }

cd "$TC" || exit 2

# The server now speaks to a real FDB cluster; GATE_CLUSTER_FILE names it (unset -> server default).
CF=(); [ -n "${GATE_CLUSTER_FILE:-}" ] && CF=(--cluster-file "$GATE_CLUSTER_FILE")

# referee gate
"$BUILD/tidepool_server" "${CF[@]}" --port 7000 --ports 16 --seed 1 --data data --terrain terrain.txt --trace-directory "$TR/g/srv" >"$TR/g/srv.log" 2>&1 &
SRV=$!; sleep 3
kill -0 $SRV 2>/dev/null || { echo "REFEREE: server died"; tail "$TR/g/srv.log"; echo "LIFT_GATE_FAIL"; exit 1; }
timeout 60 "$BUILD/tidepool_bot" --host 127.0.0.1 --port 7000 --ports 16 --count 100 --secs 20 --seed 1 --data data --terrain terrain.txt --trace-directory "$TR/g/bot" >"$TR/g/bot.log" 2>&1
BOTRC=$?
kill $SRV 2>/dev/null; pkill -9 -f tidepool_server 2>/dev/null; sleep 1
SEV=$(grep -lE 'Severity="40"' "$TR"/g/bot/trace.*.xml "$TR"/g/srv/trace.*.xml 2>/dev/null | head -1)
echo "REFEREE: exit=$BOTRC sev_error=${SEV:-none}"

# real-browser gate
"$BUILD/tidepool_server" "${CF[@]}" --port 7000 --ports 16 --seed 1 --data data --terrain terrain.txt --trace-directory "$TR/g/srv2" >"$TR/g/srv2.log" 2>&1 &
SRV2=$!; sleep 3
kill -0 $SRV2 2>/dev/null || { echo "BROWSER: server died"; echo "LIFT_GATE_FAIL"; exit 1; }
python3 web/serve.py --http-port 8787 --udp-port 7000 >"$TR/g/serve.log" 2>&1 &
BR=$!; sleep 2
timeout 120 python3 web/browser_gate.py "$SHOT"; GRC=$?
echo "BROWSER: rc=$GRC stats=$(curl -s http://127.0.0.1:8787/stats 2>/dev/null)"
kill $BR $SRV2 2>/dev/null; pkill -9 -f tidepool_server 2>/dev/null; wait 2>/dev/null

if [ "$BOTRC" = 0 ] && [ -z "$SEV" ] && [ "$GRC" = 0 ]; then echo "LIFT_GATE_PASS"; else echo "LIFT_GATE_FAIL"; exit 1; fi
