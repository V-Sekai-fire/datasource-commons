#!/usr/bin/env bash
# Bring up an ISOLATED scratch 3-process fork FDB cluster (127.0.0.1:4710-4712, ext4 data dir, small
# shard knobs so splits happen with little data) and run the three spike axes against it. Never touches
# the weftspun cluster on 4700. Run build.sh first.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
FDB="${FDB_FORK:-$HOME/fdb-fork}"
SP="${SPIKE_FDB_DIR:-$HOME/spike-5030-fdb}"
export LD_LIBRARY_PATH="$FDB"

rm -rf "$SP"; mkdir -p "$SP"/data1 "$SP"/data2 "$SP"/data3 "$SP"/logs
RND="$(head -c8 /dev/urandom | od -An -tx1 | tr -d ' \n')"
echo "sp5030:${RND}@127.0.0.1:4710,127.0.0.1:4711,127.0.0.1:4712" > "$SP/fdb.cluster"
KNOBS=(--knob_min_shard_bytes=20000 --knob_shard_bytes_ratio=0.1 --knob_shard_max_bytes_per_ksec=1000000)
for i in 1 2 3; do
  "$FDB/fdbserver.linux.x86_64" -p "127.0.0.1:$((4709 + i))" -C "$SP/fdb.cluster" \
    -d "$SP/data$i" -L "$SP/logs" --class storage "${KNOBS[@]}" > "$SP/logs/proc$i.out" 2>&1 &
done
sleep 4
"$FDB/fdbcli.linux.x86_64" -C "$SP/fdb.cluster" --exec 'configure new single ssd'
sleep 4
export FDB_CLUSTER_FILE="$SP/fdb.cluster"

echo "== axis a: determinism =="; "$HERE/determinism"
echo "== axis a: opt-invariance (-O0 vs -O2) =="; diff <("$HERE/determinism" | grep OPTLEVEL) <("$HERE/determinism_O0" | grep OPTLEVEL) && echo "  -O0 == -O2"
echo "== axis b: shard-spread =="; "$HERE/shard_spread"
echo "== axis c: AOI locality =="; "$HERE/aoi"

"$FDB/fdbcli.linux.x86_64" -C "$SP/fdb.cluster" --exec 'kill; kill all; sleep 1' >/dev/null 2>&1 || true
pkill -f "127.0.0.1:471" 2>/dev/null || true
