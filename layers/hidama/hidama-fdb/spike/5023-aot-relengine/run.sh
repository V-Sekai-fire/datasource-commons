#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>
# SPDX-License-Identifier: MIT
#
# run.sh — build, then run the differential-correctness + determinism check and the benchmark,
# capturing everything under evidence/. Nice'd so it never contends with a concurrent fdbserver
# build on the box. Exit != 0 if any correctness or determinism check fails.
set -euo pipefail
cd "$(dirname "$0")"
ITERS="${1:-200000}"
nice -n 15 ./build.sh | tee evidence/build.txt

echo "== differential correctness + determinism ==" | tee evidence/check.txt
nice -n 15 ./build/check | tee -a evidence/check.txt

echo "== determinism across opt levels (-O0/-O1/-O2/-O2-flto must be byte-identical) =="
for o in O0 O1 O2 O2lto; do nice -n 15 ./build/check_$o > evidence/out_$o.txt; done
if diff -q evidence/out_O0.txt evidence/out_O1.txt >/dev/null && \
   diff -q evidence/out_O0.txt evidence/out_O2.txt >/dev/null && \
   diff -q evidence/out_O0.txt evidence/out_O2lto.txt >/dev/null; then
	echo "PASS: -O0 == -O1 == -O2 == -O2-flto (opt level does not change results)" | tee evidence/opt_determinism.txt
else
	echo "FAIL: opt levels diverge" | tee evidence/opt_determinism.txt; exit 1
fi

echo "== benchmark: AOT+LTO vs interpreted rules-as-data ==" | tee evidence/bench.txt
nice -n 15 ./build/bench "$ITERS" | tee -a evidence/bench.txt
echo "-- two-TU -O2 (no LTO) --" | tee -a evidence/bench.txt
nice -n 15 ./build/bench_noLTO "$ITERS" | tail -n +2 | tee -a evidence/bench.txt
echo "-- single-TU -O2 (inlining ceiling) --" | tee -a evidence/bench.txt
nice -n 15 ./build/bench_1tu "$ITERS" | tail -n +2 | tee -a evidence/bench.txt

echo "== how much specialized away (symbol/size evidence) ==" | tee evidence/specialization.txt
echo "generated_aot.h specialized functions (rule-table scan + byte-decode removed at source):" \
	| tee -a evidence/specialization.txt
grep -c 'aot_edb\|aot_.*reach\|aot_.*member\|aot_.*can_' generated_aot.h | \
	sed 's/^/  specialized call sites: /' | tee -a evidence/specialization.txt
echo "done."
