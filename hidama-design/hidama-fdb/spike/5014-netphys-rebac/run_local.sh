#!/usr/bin/env bash
# Spike 5014 — drive the REBAC authority load against the local FDB (weftspun-fdb, fork 7.3.82).
# Usage: A2_PYTHON=/path/to/venv/python ./run_local.sh [procs] [threads] [dur_s] [seed]
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
PY="${A2_PYTHON:-python3}"
export LD_LIBRARY_PATH="${HOME}/fdb-fork:${LD_LIBRARY_PATH:-}"
export FDB_CLUSTER_FILE="${FDB_CLUSTER_FILE:-/mnt/fire/5-repository/weftspun-fdb/fdb.cluster}"
PROCS="${1:-4}"; THREADS="${2:-16}"; DUR="${3:-10}"; SEED="${4:-1}"
echo "procs=$PROCS threads=$THREADS dur=${DUR}s hot_frac=${MMO_HOT_FRAC:-0.02} zones=${MMO_ZONES:-64} cubes=${MMO_CUBES:-1024}"
exec "$PY" "$HERE/netphys_gen.py" "$PROCS" "$THREADS" "$DUR" "$SEED"
