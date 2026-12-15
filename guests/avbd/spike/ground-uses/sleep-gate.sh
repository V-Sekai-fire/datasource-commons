#!/usr/bin/env bash
# The sleep gate: a resting island, with sleep on, must emit a frame with no cube awake and every cube asleep, so
# netphysd keeps it silent. Planted: sleep off, and a 2 cm drop stopped after 20 ticks, must each leave cubes awake.
# Run from a scratch copy of lean/ after guest/build-native.sh built ./bench and place-gate.sh wrote place0.txt.
set -euo pipefail
frame() { python3 -c "import json,sys
for line in sys.stdin.read().splitlines():
    if line.startswith('{\"frame_awake\"'): d = json.loads(line); print(d['frame_awake'], d['frame_asleep'])"; }
fail=0
read -r awake asleep < <(AVBD_SLEEP=1 AVBD_PLACE=$PWD/place0.txt ./bench 64 0 600 2>/dev/null | frame)
echo "resting, sleep on: awake $awake asleep $asleep (must be 0 and 64)"; [[ $awake == 0 && $asleep == 64 ]] || fail=1
read -r awake asleep < <(AVBD_SLEEP=0 AVBD_PLACE=$PWD/place0.txt ./bench 64 0 600 2>/dev/null | frame)
echo "planted sleep off: awake $awake asleep $asleep (must be 64 and 0)"; [[ $awake == 64 && $asleep == 0 ]] || fail=1
awk '{ $2 = $2 + 20000000; print }' place0.txt > drop0.txt
read -r awake asleep < <(AVBD_SLEEP=1 AVBD_PLACE=$PWD/drop0.txt ./bench 64 0 20 2>/dev/null | frame)
echo "planted 2 cm drop, 20 ticks: awake $awake asleep $asleep (must be 64 and 0)"; [[ $awake == 64 && $asleep == 0 ]] || fail=1
[[ $fail == 0 ]] && echo "RESULT: PASS" || { echo "RESULT: FAIL"; exit 1; }
