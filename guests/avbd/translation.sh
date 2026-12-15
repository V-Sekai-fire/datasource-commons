#!/bin/bash
# translation.sh: the hair-to-solar-system gate. Each level is stepped at the origin and again translated by an
# absolute offset in Int64 micrometres (the wire's unit), out to the Int64 limits (about 61 AU). Positions are
# integer-metre cells plus local parts, so a whole-metre translation must give the same scene bit for bit:
# deviation exactly 0. The planted control nudges one cube by 1e-11 m and must be caught.
B=$(dirname $0)/bench
LEVELS=("16 0 300" "8 5 300 3" "27 6 300 1" "64 6 300 2")
ORIGINS=("1000000000000,0,0" "0,-6371000000000000,0" "0,1000000,0"
  "-9223372036854000000,9223372036854000000,-9223372036854000000" "123456789000000,-987654321000000,555555000000")
fail=0
for L in "${LEVELS[@]}"; do for o in "${ORIGINS[@]}"; do
  d=$(AVBD_ORIGIN_UM=$o $B $L | grep -o '"deviation_um":[0-9.e-]*' | cut -d: -f2)
  if [ "$d" != "0.000000" ]; then echo "FAIL level=[$L] origin_um=$o deviation_um=$d"; fail=1; fi
done; done
d=$(AVBD_NUDGE=11 AVBD_ORIGIN_UM=0,0,0 $B 64 6 300 2 | grep -o '"deviation_um":[0-9.e-]*' | cut -d: -f2)
if [ "$d" = "0.000000" ]; then echo "FAIL control: a 1e-11 m nudge went unseen"; fail=1; else echo "control caught: deviation_um=$d"; fi
[ $fail = 0 ] && echo "translation gate: pass"
exit $fail
