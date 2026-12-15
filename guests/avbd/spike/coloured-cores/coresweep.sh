#!/bin/bash
# Cores sweep: per level, blocks K and cores T (pinned with taskset to cores 4..4+T-1), mean ms per tick over
# seeds 1-3, the seeds that pass, and whether the digest is the same for every T at that K.
cd "$(dirname "$0")"
for lv in "124 0" "64 6" "125 6" "216 6"; do
 for K in 1 2 4 8 16; do
  ref=""
  for T in 1 2 4; do
   [ $K = 1 ] && [ $T != 1 ] && continue
   ms=0; pass=0; same=yes
   for s in 1 2 3; do
    r=$(AVBD_K=$K AVBD_THREADS=$T taskset -c 4-$((3+T)) ./bench $lv 300 $s 0)
    grep -q '"pass":true' <<<"$r" && pass=$((pass+1))
    ms=$(python3 -c "import json,sys; print($ms + json.loads(sys.argv[1])['ms_mean'])" "$r")
    d=$(grep -o '"digest":"[0-9]*"' <<<"$r")
    [ $T = 1 ] && ref="$ref$d" || { grep -q "$d" <<<"$ref" || same=no; }
   done
   printf 'level=[%s] K=%s T=%s ms=%.3f pass=%d/3 same_as_T1=%s\n' "$lv" $K $T $(python3 -c "print($ms/3)") $pass $same
  done
 done
done
echo "== frontier at K=4 T=2 and K=8 T=4 (7 levels x 8 seeds, 3 defects)"
AVBD_K=4 AVBD_THREADS=2 ./frontier.sh 0 1 2 3
AVBD_K=8 AVBD_THREADS=4 ./frontier.sh 0 1 2 3
