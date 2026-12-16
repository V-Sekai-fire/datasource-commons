#!/usr/bin/env bash
# MicroC <-> vsrel (microc.vsrel): example.vsrel against example.expected, then a planted relation (sub mapped to
# add) that must not match. Usage: check.sh <dir with vsrel_to_json, vkrc and vkr_native>. Exits 1 on any miss.
set -eu
B=$1; D=$(cd "$(dirname "$0")" && pwd); W=$(mktemp -d); fail=0
run() { cat "$1" "$D/example.vsrel" >"$W/p.vsrel"
	if ! "$B/vsrel_to_json" "$W/p.vsrel" "$W/p.json" >"$W/err" 2>&1 || ! "$B/vkrc" "$W/p.json" "$W/p.vkr" >>"$W/err" 2>&1; then
		echo error; return; fi
	"$B/vkr_native" "$W/p.vkr"; }
if [ "$(run "$D/microc.vsrel")" = "$(cat "$D/example.expected")" ]; then echo "ok   example: forwards and backwards"
else echo "FAIL example: differs from example.expected"; fail=1; fi
sed "/  | op == #'sub/{n;s/name == #'sub/name == #'add/}" "$D/microc.vsrel" >"$W/planted.vsrel"
if grep -q "name == #'add" <(sed -n "/op == #'sub/{n;p}" "$W/planted.vsrel") && [ "$(run "$W/planted.vsrel")" != "$(cat "$D/example.expected")" ]; then
	echo "ok   planted: sub mapped to add is caught"
else echo "FAIL planted: the wrong relation matched (or was not planted)"; fail=1; fi
exit $fail
