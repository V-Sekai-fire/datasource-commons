#!/bin/bash
# run.sh [scenes...]: every engine on each scene, then the diff.
cd $(dirname $0)
J=${JOLT_BENCH:-/mnt/fire/5-repository/interactor-jolt-guest/result-bench-diff/bin/jolt_bench}
A=${AVBD_BENCH:-$(dirname $0)/../../bench}
M=${MJC_TRACE:-$(dirname $0)/mjc_trace}
for s in ${@:-fall spin rest slide corner tower8 throw}; do
  T=$(cat $s.ticks)
  $M $s.start $T 16 $s.mj
  AVBD_START=$s.start AVBD_TRACE=$s.avbd $A 1 0 $T >/dev/null 2>&1
  JOLT_START=$s.start JOLT_TRACE=$s.jolt $J 1 0 $T 0 >/dev/null 2>&1
  python3 diff.py $s
done
