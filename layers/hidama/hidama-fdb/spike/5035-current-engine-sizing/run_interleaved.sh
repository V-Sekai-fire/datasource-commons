#!/usr/bin/env bash
# run_interleaved.sh <loadclient>
# One session at 10 and at 20 entities, on one core and on two cores in turn, twice: 8 runs under one
# hold of the desk lock, so both sizes see the same desk and lab. It waits for the lock, then inside it
# for a quiet desk (1-minute load under 6 on three checks 20 s apart, at most 10 minutes). Writes
# data/players-ab/{one,two}/.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
loadclient="${1:?usage: run_interleaved.sh <loadclient>}"
lock="$HOME/.local/state/hidama-lab/desk.lock"
exec 9>>"$lock"
flock -x -w 7200 9
echo "locked at $(date -u +%H:%M:%S): $(cut -d' ' -f1-3 /proc/loadavg)"
calm=0
waited=0
while [ "$calm" -lt 3 ] && [ "$waited" -lt 600 ]; do
	if awk '{exit !($1 < 6.0)}' /proc/loadavg; then calm=$((calm + 1)); else calm=0; fi
	sleep 20
	waited=$((waited + 20))
done
echo "settled at $(date -u +%H:%M:%S) after ${waited} s: $(cut -d' ' -f1-3 /proc/loadavg)"
export T5_PLAYERS_OUT="$here/data/players-ab" T5_DESK_LOCK_HELD=1
for repetition in 1 2; do
	for size in one two; do
		for entities in 10 20; do
			echo "run at $(date -u +%H:%M:%S): repetition $repetition, $size, $entities entities, load $(cut -d' ' -f1-3 /proc/loadavg)"
			"$here/run_players.sh" "$loadclient" "$size" "$entities" 15 1
		done
	done
done
echo "released at $(date -u +%H:%M:%S)"
