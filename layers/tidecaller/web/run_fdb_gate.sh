#!/usr/bin/env bash
# TRANSITIONAL SCAFFOLD — the Slice 1 TEST: run the lift gate (run_gates.sh) with the server pointed at an
# already-running FoundationDB cluster, then read the keyspace back to prove the world is really in FDB.
# Setup is separate: stand the cluster up first with fdb_up.sh, pass its cluster file here, and tear it down
# with fdb_down.sh afterwards. Evaporates with run_gates.sh.
#
# Usage:  run_fdb_gate.sh <build-dir> [cluster-file]
#   cluster-file defaults to $GATE_CLUSTER_FILE (the CLUSTER_FILE= that fdb_up.sh prints).
#   FDBCLI may override the fdbcli binary; by default it is resolved from the flake.
#
# Typical run:
#   eval "$(layers/tidecaller/web/fdb_up.sh)"          # sets CLUSTER_FILE
#   GATE_CLUSTER_FILE="$CLUSTER_FILE" layers/tidecaller/web/run_fdb_gate.sh <build-dir>
#   layers/tidecaller/web/fdb_down.sh
set -u -o pipefail

BUILD="${1:?usage: run_fdb_gate.sh <build-dir> [cluster-file]}"
HERE="$(cd "$(dirname "$0")" && pwd)"            # layers/tidecaller/web
REPO="$(cd "$HERE/../../.." && pwd)"             # repo root
CF="${2:-${GATE_CLUSTER_FILE:-}}"
[ -n "$CF" ] && [ -f "$CF" ] || { echo "FDB_GATE_FAIL (no cluster file; run fdb_up.sh first and pass CLUSTER_FILE)"; exit 1; }

nf() { nix build --extra-experimental-features 'nix-command flakes' --no-link --print-out-paths "$REPO#$1" 2>/dev/null; }
FDBCLI="${FDBCLI:-$(nf fdbcli)/bin/fdbcli}"
[ -x "$FDBCLI" ] || { echo "FDB_GATE_FAIL (no fdbcli at $FDBCLI)"; exit 1; }

# Run the lift gate (referee + real-browser playthrough) against the cluster.
GATE_CLUSTER_FILE="$CF" bash "$HERE/run_gates.sh" "$BUILD"; GATERC=$?

# --- Slice 1 keyspace readback: the world must really be in FDB. ---
# The ("tidepool",) subspace packs to the prefix \x02tidepool\x00 .. \x02tidepool\x01: text elements are
# Tuple UTF8 strings (type code 0x02), matching the Python bindings' str packing (see fdb_layer_fdb.cpp).
SUB_BEGIN='\x02tidepool\x00'
SUB_END='\x02tidepool\x01'
# Count keys in [begin,end) whose printed form contains the marker (fdbcli prints a byte string's printable
# bytes literally, so the subspace name shows through); robust to fdbcli's exact line formatting.
keycount() { timeout 10 "$FDBCLI" -C "$CF" --exec "getrangekeys \"$1\" \"$2\" 10000" 2>/dev/null | grep -c "$3"; }
NKEYS=$(keycount "$SUB_BEGIN" "$SUB_END" 'tidepool')
# Planted control: a subspace the world never writes must come back empty, or the readback is blind.
NCTRL=$(keycount '\x02zzznone\x00' '\x02zzznone\x01' 'zzznone')
echo "READBACK: tidepool_keys=$NKEYS control_keys=$NCTRL"

if [ "$GATERC" = 0 ] && [ "$NKEYS" -gt 0 ] && [ "$NCTRL" = 0 ]; then
	echo "FDB_GATE_PASS"
else
	echo "FDB_GATE_FAIL (gate=$GATERC keys=$NKEYS control=$NCTRL)"
	exit 1
fi
