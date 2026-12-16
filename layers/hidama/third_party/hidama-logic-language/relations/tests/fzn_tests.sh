#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# fzn_tests.sh <build-dir>: each MiniZinc problem in tests/fzn (flattened from its .mzn with MiniZinc's standard
# library, `minizinc -c --solver gecode -G std`) through fzn_to_vsrel.py, the compiler and the native runtime; its
# answers must be tests/fzn/<name>.expected, which `fzn_to_vsrel.py --check` (MiniZinc with Gecode) accepted.
# <build-dir> holds vsrel_to_json, vkrc and vkr_native.
set -u
B=$1; here=$(cd "$(dirname "$0")/.." && pwd); w=$(mktemp -d); fails=0
for f in "$here"/tests/fzn/*.fzn; do
	e=$(basename "$f" .fzn)
	if python3 "$here/tests/fzn_to_vsrel.py" "$f" "$w/$e.vsrel" && "$B/vsrel_to_json" "$w/$e.vsrel" "$w/$e.json" &&
		"$B/vkrc" "$w/$e.json" "$w/$e.vkr" && "$B/vkr_native" "$w/$e.vkr" > "$w/$e.out" &&
		cmp -s "$w/$e.out" "$here/tests/fzn/$e.expected"; then
		echo "ok: $e"
	else
		echo "FAIL: $e"
		fails=$((fails + 1))
	fi
done
rm -rf "$w"
exit $((fails > 0))
