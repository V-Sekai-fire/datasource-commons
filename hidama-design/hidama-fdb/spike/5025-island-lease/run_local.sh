#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>
# SPDX-License-Identifier: MIT
#
# Spike 5025 - bring up a THROWAWAY single-node scratch FDB (port 4850, distinct from weftspun's
# 4700/8200/8210 and the 4801 staging node), then measure the three island-lease unknowns.
# Everything local + free. Tears the scratch cluster down on exit.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
FDB="${HOME}/fdb-fork"
PY="${A2_PYTHON:-/home/fire/a2-venv/bin/python}"   # a venv with the `fdb` bindings (api 730)
SCRATCH="${SPIKE_SCRATCH:-/home/fire/spike-5025-fdb}"
PORT="${SPIKE_PORT:-4850}"
WHICH="${1:-all}"

export LD_LIBRARY_PATH="${FDB}:${LD_LIBRARY_PATH:-}"
export FDB_CLUSTER_FILE="${SCRATCH}/fdb.cluster"
export SPIKE_STATUS_DIR="${SCRATCH}"
export PYTHONPATH="${HERE}:${PYTHONPATH:-}"

pid=""
cleanup() { [ -n "$pid" ] && kill "$pid" 2>/dev/null || true; }
trap cleanup EXIT

rm -rf "$SCRATCH"; mkdir -p "$SCRATCH/data" "$SCRATCH/logs"
echo "spike5025:spike5025@127.0.0.1:${PORT}" > "$SCRATCH/fdb.cluster"
"${FDB}/fdbserver.linux.x86_64" -p "127.0.0.1:${PORT}" -C "$SCRATCH/fdb.cluster" \
  -d "$SCRATCH/data" -L "$SCRATCH/logs" --class unset > "$SCRATCH/logs/stdout.log" 2>&1 &
pid=$!
sleep 4
"${FDB}/fdbcli.linux.x86_64" -C "$SCRATCH/fdb.cluster" --exec 'configure new single ssd' >/dev/null
sleep 2
"${FDB}/fdbcli.linux.x86_64" -C "$SCRATCH/fdb.cluster" --exec 'status minimal'
echo
"$PY" "${HERE}/measure.py" "$WHICH"
