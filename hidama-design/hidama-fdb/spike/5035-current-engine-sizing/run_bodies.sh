#!/usr/bin/env bash
# run_bodies.sh <tick_cost> <guest.elf> [cpu] -- tick cost against bodies per zone, one pinned core.
# Holds the desk lock for the whole sweep; writes data/bodies.tsv and data/bodies-env.txt.
# Then the shared-CPU quota emulation (it models the host's shared-cpu-1x): paced held runs under CPUQuota=6.25%, CPUQuotaPeriodSec=80ms.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tick_cost="${1:?usage: run_bodies.sh <tick_cost> <guest.elf> [cpu]}"
guest="${2:?usage: run_bodies.sh <tick_cost> <guest.elf> [cpu]}"
cpu="${3:-7}"
lock="$HOME/.local/state/hidama-lab/desk.lock"
out="$here/data"
mkdir -p "$out"

sweep() {
	"$here/pin_lab.sh" away "$cpu"
	trap '"$here/pin_lab.sh" restore' EXIT
	trap 'exit 1' TERM INT
	{
		date -u +%FT%TZ
		uptime
		grep -m1 'model name' /proc/cpuinfo
		echo "cpu $cpu, guest sha256 $(sha256sum "$guest" | cut -d' ' -f1)"
	} >"$out/bodies-env.txt"
	printf 'scene\tbodies\ttick\twall_ns\tinstructions\tawake\n' >"$out/bodies.tsv"
	for scene_ticks in held:192 pile:640 rest:384; do
		scene="${scene_ticks%%:*}"
		ticks="${scene_ticks##*:}"
		for bodies in 1 2 4 8 16 32 64 100 150 200 256; do
			if [ "$scene" != held ] && [ "$bodies" -lt 16 ]; then continue; fi
			taskset -c "$cpu" "$tick_cost" "$guest" "$scene" "$bodies" "$ticks" | tail -n +2 >>"$out/bodies.tsv"
		done
	done
	printf 'scene\tbodies\ttick\twall_ns\tinstructions\tawake\n' >"$out/bodies-shared-quota.tsv"
	for bodies in 1 2 4 8 16; do
		systemd-run --user --scope --quiet -p CPUQuota=6.25% -p CPUQuotaPeriodSec=80ms \
			taskset -c "$cpu" "$tick_cost" "$guest" held "$bodies" 320 --paced 2>>"$out/bodies-shared-quota.log" |
			tail -n +2 >>"$out/bodies-shared-quota.tsv"
	done
	uptime >>"$out/bodies-env.txt"
}
export -f sweep
export here tick_cost guest cpu out
flock "$lock" bash -c sweep
