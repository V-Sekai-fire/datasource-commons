#!/usr/bin/env bash
# pin_lab.sh away <cpus-to-free> | restore -- move the lab's fdbservers off the measured cores for a
# locked run, and put them back. Only processes of the hidama-lab-fdb@ units are touched (never weftspun).
# The saved masks live in $LAB_PIN_STATE.
set -euo pipefail
state="${LAB_PIN_STATE:-$HOME/.local/state/hidama-lab/t5-pinned-masks}"
all="$(seq -s, 0 $(($(nproc) - 1)))"
case "${1:?usage: pin_lab.sh away <cpus> | restore}" in
away)
	keep="$(python3 -c 'import sys; free={int(c) for c in sys.argv[1].split(",")}; print(",".join(str(c) for c in range(int(sys.argv[2])) if c not in free))' "${2:?cpus}" "$(nproc)")"
	: >"$state"
	for pid in $(pgrep -u "$(id -u)" -x fdbserver || true); do
		grep -q '/hidama-lab-fdb@' "/proc/$pid/cgroup" 2>/dev/null || continue
		echo "$pid $(taskset -pc "$pid" | sed 's/.*: //')" >>"$state"
		taskset -apc "$keep" "$pid" >/dev/null
	done
	echo "pinned $(wc -l <"$state") lab fdbserver(s) to $keep"
	;;
restore)
	while read -r pid mask; do
		taskset -apc "${mask:-$all}" "$pid" >/dev/null 2>&1 || true
	done <"$state"
	echo "restored $(wc -l <"$state") lab fdbserver(s)"
	;;
esac
