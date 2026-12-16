#!/usr/bin/env bash
# run_all_players.sh <loadclient> -- the player ramps at each size, in cut order (one core first).
# T5_SIZES picks the sizes, T5_SESSIONS the session counts at 20 entities; the entity ramp at one
# session always runs.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
loadclient="${1:?usage: run_all_players.sh <loadclient>}"
for size in ${T5_SIZES:-one two shared}; do
	# shellcheck disable=SC2086
	"$here/run_players.sh" "$loadclient" "$size" 20 15 ${T5_SESSIONS:-0 1 2 3 4 6 8 12}
	for entities in 1 2 5 10; do
		"$here/run_players.sh" "$loadclient" "$size" "$entities" 15 1
	done
done
