#!/usr/bin/env bash
# run_players.sh <loadclient> <one|two|shared> <entities> <hertz> <sessions...>
# One locked run per session count: a fresh zone on a fresh t5-netphysd (node_under_test.sh), the load
# client on cores 4-5, the lab's fdbservers moved off cores 4-7 for the run. Sessions 0 is the idle
# baseline (no client). Per run it keeps, under data/players/<size>/ (or $T5_PLAYERS_OUT/<size>/): the
# client's JSON line, netphysd's CPU samples, its journal (the 64-tick debug lines are the tick evidence)
# and the lab cluster's workload counters and latency probe. analyze.py reads them. With
# T5_DESK_LOCK_HELD set, the caller holds the desk lock and the runs do not take it again.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
usage="usage: run_players.sh <loadclient> <one|two|shared> <entities> <hertz> <sessions...>"
loadclient="${1:?$usage}"
size="${2:?$usage}"
entities="${3:?$usage}"
hertz="${4:?$usage}"
shift 4
state="${T5_STATE:-$HOME/.local/state/t5-sizing}"
fdbcli="${T5_FDBCLI:-$HOME/.local/state/hidama-lab/pinned/fdbcli}"
lock="$HOME/.local/state/hidama-lab/desk.lock"
seconds="${T5_SECONDS:-20}"
warmup="${T5_WARMUP:-5}"
client_cpus="${T5_CLIENT_CPUS:-4,5}"
out="${T5_PLAYERS_OUT:-$here/data/players}/$size"
mkdir -p "$out"

next_zone() { # zones 9001..9060 are seeded (seed + seed_players); each run takes a fresh one
	local file="$state/next-zone" zone
	zone="$(cat "$file" 2>/dev/null || echo 9001)"
	echo $((zone + 1)) >"$file"
	echo "$zone"
}

workload() { # the lab cluster's transaction rates, latency probe and process count, one JSON line
	timeout 20 "$fdbcli" -C "$state/fdb.cluster" --exec 'status json' 2>/dev/null | python3 -c '
import json, sys, time
s = json.load(sys.stdin)["cluster"]
w = s.get("workload", {}).get("transactions", {})
o = s.get("workload", {}).get("operations", {})
p = s.get("latency_probe", {})
print(json.dumps({"time": time.time(), "committed_hz": w.get("committed", {}).get("hz"),
    "started_hz": w.get("started", {}).get("hz"), "conflicted_hz": w.get("conflicted", {}).get("hz"),
    "reads_hz": o.get("reads", {}).get("hz"), "writes_hz": o.get("writes", {}).get("hz"),
    "processes": len(s.get("processes", {})),
    "probe_grv_s": p.get("transaction_start_seconds"), "probe_read_s": p.get("read_seconds"),
    "probe_commit_s": p.get("commit_seconds"),
    "redundancy": s.get("configuration", {}).get("redundancy_mode")}))' || echo '{}'
}

one_run() {
	local sessions="$1" zone cubes pid sampler started ended tag
	zone="$(next_zone)"
	cubes=$((sessions * entities))
	[ "$cubes" -ge 16 ] || cubes=16
	tag="n${sessions}-e${entities}-h${hertz}-z${zone}"
	"$here/pin_lab.sh" away 4,5,6,7
	trap '"$here/pin_lab.sh" restore; "$here/node_under_test.sh" stop' EXIT
	trap 'exit 1' TERM INT
	started="$(date +%s.%N)"
	"$here/node_under_test.sh" start "$zone" "$cubes" "$size"
	for _ in $(seq 1 120); do
		journalctl --user -u t5-netphysd --since "@${started%.*}" -o cat 2>/dev/null | grep -q "zone=$zone sim tick" && break
		sleep 0.5
	done
	pid="$("$here/node_under_test.sh" pid)"
	(
		while kill -0 "$pid" 2>/dev/null; do
			read -r -a fields <"/proc/$pid/stat" || break
			printf '%s\t%s\t%s\n' "$(date +%s.%N)" "${fields[13]}" "${fields[14]}"
			sleep 0.5
		done
	) >"$out/$tag.cpu.tsv" &
	sampler=$!
	workload >"$out/$tag.fdb.jsonl"
	if [ "$sessions" -gt 0 ]; then
		taskset -c "$client_cpus" "$loadclient" run --cert-dir "$state/certs" --port 7483 --zone "$zone" \
			--sessions "$sessions" --entities "$entities" --hertz "$hertz" --seconds "$seconds" \
			--warmup "$warmup" --reset --player-base 1000 >"$out/$tag.client.json" 2>"$out/$tag.client.err" || true
	else
		sleep "$((seconds + warmup))"
		echo '{}' >"$out/$tag.client.json"
	fi
	ended="$(date +%s.%N)"
	workload >>"$out/$tag.fdb.jsonl"
	kill "$sampler" 2>/dev/null || true
	journalctl --user -u t5-netphysd --since "@${started%.*}" -o short-unix --no-pager >"$out/$tag.journal" 2>/dev/null || true
	"$here/node_under_test.sh" stop
	"$here/pin_lab.sh" restore
	trap - EXIT
	printf '{"tag":"%s","size":"%s","sessions":%s,"entities":%s,"hertz":%s,"zone":%s,"cubes":%s,"started":%s,"ended":%s,"seconds":%s,"warmup":%s,"clk_tck":%s,"load":"%s"}\n' \
		"$tag" "$size" "$sessions" "$entities" "$hertz" "$zone" "$cubes" "$started" "$ended" "$seconds" "$warmup" \
		"$(getconf CLK_TCK)" "$(cut -d' ' -f1-3 /proc/loadavg)" >>"$out/runs.jsonl"
	echo "$tag: $(cat "$out/$tag.client.json")"
}
export -f one_run next_zone workload
export here loadclient size entities hertz state fdbcli seconds warmup client_cpus out

for sessions in "$@"; do
	if [ -n "${T5_DESK_LOCK_HELD:-}" ]; then # the caller holds the desk lock across several runs
		bash -c "one_run $sessions"
	else
		flock "$lock" bash -c "one_run $sessions"
	fi
done
