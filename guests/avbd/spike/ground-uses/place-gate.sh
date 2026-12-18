#!/usr/bin/env bash
# The PLACE gate: the ground's islands, sent as RESET + PLACE ops, must give the same digest as the same poses
# written straight into the world (AVBD_START), and rest. Planted: an unknown opcode, and no solver iterations
# with a 2 cm drop, must both fail. Run from a scratch copy of lean/ after guest/build-native.sh built ./bench.
set -euo pipefail
G=$(cd "$(dirname "$0")/../.." && pwd)
L=${LEAN:-$HOME/.elan/toolchains/leanprover--lean4---v4.34.1}
mkdir -p olean/Cube
$L/bin/lean -o olean/Cube/Uses.olean Cube/Uses.lean
LEAN_PATH=olean $L/bin/lean --run "$G/spike/ground-uses/gen.lean"
field() { python3 -c "import json,sys; print(json.loads(sys.stdin.read().splitlines()[-1])['$1'])"; }
fail=0
for k in 0 1 2 3; do
  cut -d' ' -f1-7 island$k.txt > place$k.txt
  a=$(AVBD_PLACE=$PWD/place$k.txt ./bench 64 0 600 2>/dev/null)
  b=$(AVBD_START=$PWD/island$k.txt ./bench 64 0 600 2>/dev/null)
  da=$(field digest <<<"$a"); db=$(field digest <<<"$b"); pa=$(field pass <<<"$a")
  echo "island $k place $da start $db rest $pa"
  [[ $da == "$db" && $pa == True ]] || fail=1
done
p=$(AVBD_PLACE_PLANT=1 AVBD_PLACE=$PWD/place0.txt ./bench 64 0 600 2>/dev/null | field digest)
s=$(AVBD_START=$PWD/island0.txt ./bench 64 0 600 2>/dev/null | field digest)
echo "planted unknown opcode: digest $p (must differ from $s)"; [[ $p != "$s" ]] || fail=1
awk '{ $2 = $2 + 15000000; print }' place0.txt > drop0.txt
d=$(AVBD_PLACE=$PWD/drop0.txt ./bench 64 0 600 0 1 2>/dev/null | field pass)
echo "planted no iterations, 2 cm drop: rest $d (must be False)"; [[ $d == False ]] || fail=1
[[ $fail == 0 ]] && echo "RESULT: PASS" || { echo "RESULT: FAIL"; exit 1; }
