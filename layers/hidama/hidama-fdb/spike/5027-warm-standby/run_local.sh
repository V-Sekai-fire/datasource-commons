#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>
# SPDX-License-Identifier: MIT
#
# Spike 5027 - throwaway scratch fork fdbserver (port 4854, distinct from weftspun 4700/8200/8210
# and 5025's 4850), then measure the warm-standby failover. Self-cleaning with a PID-SCOPED kill
# (never pkill - that tripped an exit-144 quirk on this desk).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
FDB="${HOME}/fdb-fork"
PY="${A2_PYTHON:-/home/fire/a2-venv/bin/python}"
SCRATCH="${SPIKE_SCRATCH:-/home/fire/spike-5027-fdb}"
PORT="${SPIKE_PORT:-4854}"
WHICH="${1:-all}"

export LD_LIBRARY_PATH="${FDB}:${LD_LIBRARY_PATH:-}"
export FDB_CLUSTER_FILE="${SCRATCH}/fdb.cluster"
export SPIKE_STATUS_DIR="${SCRATCH}"
export PYTHONPATH="${HERE}:${PYTHONPATH:-}"

pid=""
cleanup() { [ -n "$pid" ] && kill "$pid" 2>/dev/null || true; }   # PID-scoped, not pkill
trap cleanup EXIT

rm -rf "$SCRATCH"; mkdir -p "$SCRATCH/data" "$SCRATCH/logs"
echo "spike5027:spike5027@127.0.0.1:${PORT}" > "$SCRATCH/fdb.cluster"
"${FDB}/fdbserver.linux.x86_64" -p "127.0.0.1:${PORT}" -C "$SCRATCH/fdb.cluster" \
  -d "$SCRATCH/data" -L "$SCRATCH/logs" --class unset > "$SCRATCH/logs/stdout.log" 2>&1 &
pid=$!
sleep 4
"${FDB}/fdbcli.linux.x86_64" -C "$SCRATCH/fdb.cluster" --exec 'configure new single ssd' >/dev/null
sleep 2
"${FDB}/fdbcli.linux.x86_64" -C "$SCRATCH/fdb.cluster" --exec 'status minimal'
echo
"$PY" "${HERE}/measure.py" "$WHICH"
