#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>
# SPDX-License-Identifier: MIT
#
# run.sh — build, then run differential correctness + determinism, prove the codegen is byte-
# identical across two separate processes, benchmark the three engines, and (if bpftrace + sudo are
# available) capture a real on-CPU profile of each engine. Everything is nice'd so it never contends
# with a concurrent fdbserver build on the box. Exit != 0 if any correctness/determinism check fails.
set -euo pipefail
cd "$(dirname "$0")"
ITERS="${1:-60000}"
PROF_ITERS="${2:-400000}"
nice -n 15 ./build.sh | tee evidence/build.txt

echo "== differential correctness + determinism + codegen reproducibility ==" | tee evidence/check.txt
nice -n 15 ./build/check | tee -a evidence/check.txt

echo "== codegen reproducible across two separate processes ==" | tee evidence/codegen_determinism.txt
H1=$(nice -n 15 ./build/check | grep 'FNV-1a')
H2=$(nice -n 15 ./build/check | grep 'FNV-1a')
echo "run 1: $H1" | tee -a evidence/codegen_determinism.txt
echo "run 2: $H2" | tee -a evidence/codegen_determinism.txt
if [ "$H1" = "$H2" ]; then
	echo "PASS: emitted machine code is byte-identical across processes" | tee -a evidence/codegen_determinism.txt
else
	echo "FAIL: codegen differs across processes" | tee -a evidence/codegen_determinism.txt
	exit 1
fi

echo "== benchmark: interpreter vs 5023 clang-LTO AOT vs asmjit JIT ==" | tee evidence/bench.txt
nice -n 15 ./build/bench "$ITERS" | tee -a evidence/bench.txt

# -- three-way on-CPU profile via bpftrace (perf is broken on this WSL2 kernel; profile:hz resolves
# -- stacks from BTF). We sample instruction pointers filtered by comm, capture /proc/pid/maps, then
# -- classify each sample by module (JIT emitted code vs bench binary vs libc/libstdc++) and
# -- symbolize the hot bench-binary frames offline (profsum.py). Best-effort: skipped if no sudo/BTF.
profile_engine() {
	local eng="$1"
	command -v bpftrace >/dev/null || { echo "bpftrace absent — skipping $eng profile"; return 1; }
	[ -r /sys/kernel/btf/vmlinux ] || { echo "no BTF — skipping"; return 1; }
	nice -n 15 ./build/bench "$PROF_ITERS" "$eng" >/dev/null 2>&1 &
	local pid=$!
	sleep 2
	cat "/proc/$pid/maps" > "evidence/maps_${eng}.txt" 2>/dev/null || true
	sudo -n env BPFTRACE_BTF=/sys/kernel/btf/vmlinux bpftrace -e \
		"profile:hz:999 /comm == \"bench\"/ { @[reg(\"ip\")] = count(); } interval:s:15 { exit(); }" \
		2>/dev/null | grep -oE '@\[[0-9]+\]: [0-9]+' | tr -d '@[]' > "evidence/ip_${eng}.txt" \
		|| echo "bpftrace failed for $eng (need sudo?)"
	kill "$pid" 2>/dev/null || true
	wait "$pid" 2>/dev/null || true
}
if profile_engine interp && profile_engine aot && profile_engine jit; then
	echo "== three-way on-CPU profile (bpftrace profile:hz, classified + symbolized) ==" \
		| tee evidence/profile.txt
	python3 -I profsum.py . | tee -a evidence/profile.txt
fi

echo "done."
