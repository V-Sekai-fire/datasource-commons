#!/usr/bin/env bash
# Step 1 gate: a driven cube (kernel slot 31) with no contacts lands exactly on its target, in the kernel and the
# Lean oracle path; the planted control (host ignores the target) must miss it. Usage: target_gate.sh <bench>
B=${1:?bench}; T=$(mktemp -d); fail=0
want="0 0.300000 5.000000 -0.200000 1.000000 0.000000 0.000000 0.000000"
run() { AVBD_TARGET=300000,5000000,-200000 AVBD_DUMP=$T/d "$@" 1 0 10 0 0 $kernel >/dev/null 2>&1; sed -n '/end/{n;p}' $T/d; }
for kernel in 1 0; do
  got=$(run "$B"); [ "$got" = "$want" ] && echo "PASS kernel=$kernel" || { echo "FAIL kernel=$kernel: $got"; fail=1; }
done
kernel=1; got=$(AVBD_PLANT_IGNORE_TARGET=1 run "$B")
[ "$got" != "$want" ] && echo "PASS control caught ($got)" || { echo "FAIL control not caught"; fail=1; }
rm -rf $T; echo "RESULT: $([ $fail = 0 ] && echo PASS || echo FAIL)"; exit $fail
