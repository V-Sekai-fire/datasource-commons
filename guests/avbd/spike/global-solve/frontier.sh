#!/bin/bash
# Turbo ladder frontier: levels (width, drop um) x candidate; score worst and mean tick us; gate every tick solved and the
# dropped brick resting on the apex. Planted defect: gravity sign flipped must fail the gate.
SOLVE=/home/fire/.claude/jobs/919df94c/tmp/turbocodec/timed/solve; cand=$1
for lv in "8 200000" "8 1000000" "16 200000" "16 1000000"; do
  printf "cand=$cand [$lv]: "; set -- $lv; python3 rung2.py $SOLVE $1 90 $2 $cand 2>&1 | tail -1 | sed 's/.*gate/gate/'
done
