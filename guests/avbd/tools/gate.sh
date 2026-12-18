#!/bin/sh
# The native gates, run against ./bench (guest/build-native.sh):
# - frontier: with no defect every level passes 8/8 seeds; each planted defect (1 no iterations, 2 a wide
#   margin, 3 gravity upside down) must fail every seed of every level, or the check cannot fail.
# - translation.sh: a whole-metre translation steps bit for bit the same; its planted 1e-11 m nudge is caught.
set -u
cd "$(dirname "$0")/.."
fail=0
out=$(bash frontier.sh 0 1 2 3 2>/dev/null | grep '^defect=')
echo "$out"
bad=$(echo "$out" | grep '^defect=0 ' | grep -v 'pass=8/8')
[ -z "$bad" ] || { echo "FAIL: the clean engine misses a seed:"; echo "$bad"; fail=1; }
bad=$(echo "$out" | grep -v '^defect=0 ' | grep -v 'pass=0/8')
[ -z "$bad" ] || { echo "FAIL: a planted defect passed a seed, so the check cannot fail:"; echo "$bad"; fail=1; }
[ "$(echo "$out" | grep -c '^defect=')" = 28 ] || { echo "FAIL: expected 28 frontier rows"; fail=1; }
bash translation.sh || fail=1
[ $fail = 0 ] && echo "gates: pass"
exit $fail
