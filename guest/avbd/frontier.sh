#!/bin/bash
# frontier.sh <defects...>: each level x 8 seeds -> pass count and mean step ms per (level, defect).
# Extra bench args (after defect) come from $BENCH_EXTRA.
B=$(dirname $0)/bench
LEVELS=("16 0" "4 5" "6 5" "8 5" "27 6" "64 6" "55 7")
for d in "$@"; do for L in "${LEVELS[@]}"; do
  n=0; ms=0
  for s in 1 2 3 4 5 6 7 8; do
    r=$($B $L 300 $s $d $BENCH_EXTRA | grep -m1 '"engine"')
    echo "$r" | grep -q '"pass":true' && n=$((n+1))
    ms=$(python3 -c "import json,sys; print($ms + json.loads(sys.argv[1])['ms_mean'])" "$r")
  done
  printf 'defect=%s level=[%s] pass=%d/8 ms=%.3f\n' $d "$L" $n $(python3 -c "print($ms/8)")
done; done
