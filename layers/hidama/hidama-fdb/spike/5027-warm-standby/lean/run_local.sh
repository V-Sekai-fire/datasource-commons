#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>
# SPDX-License-Identifier: MIT
#
# Spike 5027 (Lean) - build the warm-standby correctness gate against the repo's FdbStorage FFI,
# bring up a throwaway scratch fork fdbserver (port 4856, distinct from weftspun 4700/8200/8210,
# 5025's 4850 and the Python 5027's 4854), run it, tear down. PID-scoped kill, never pkill.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
FDB="${HOME}/fdb-fork"
LAKE="${LAKE:-${HOME}/.elan/bin/lake}"
SCRATCH="${SPIKE_SCRATCH:-/home/fire/spike-5027-lean-fdb}"
PORT="${SPIKE_PORT:-4856}"

export HIDAMA_LIBFDB_C="${HIDAMA_LIBFDB_C:-${FDB}/hdr/usr/lib/libfdb_c.so}"
export HIDAMA_INCLUDE="${HIDAMA_INCLUDE:-${FDB}/hdr/usr/include}"

pid=""
cleanup() { [ -n "$pid" ] && kill "$pid" 2>/dev/null || true; }   # PID-scoped, not pkill
trap cleanup EXIT

( cd "$HERE" && "$LAKE" build warmstandby )

rm -rf "$SCRATCH"; mkdir -p "$SCRATCH/data" "$SCRATCH/logs"
echo "s5027l:s5027l@127.0.0.1:${PORT}" > "$SCRATCH/fdb.cluster"
LD_LIBRARY_PATH="${FDB}" "${FDB}/fdbserver.linux.x86_64" -p "127.0.0.1:${PORT}" \
  -C "$SCRATCH/fdb.cluster" -d "$SCRATCH/data" -L "$SCRATCH/logs" --class unset \
  > "$SCRATCH/logs/out.log" 2>&1 &
pid=$!
sleep 4
"${FDB}/fdbcli.linux.x86_64" -C "$SCRATCH/fdb.cluster" --exec 'configure new single ssd' >/dev/null
sleep 2
"${FDB}/fdbcli.linux.x86_64" -C "$SCRATCH/fdb.cluster" --exec 'status minimal'
echo
"$HERE/.lake/build/bin/warmstandby" "$SCRATCH/fdb.cluster"
