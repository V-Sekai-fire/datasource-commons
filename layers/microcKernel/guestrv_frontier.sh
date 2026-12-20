#!/usr/bin/env bash
# The frontier of GuestRV's Zve64x levels (CHANGELOG.md is the record; the `frontier-learning` skill the method).
# Each level runs 8 seeds, each one SEW and LMUL situation with its own programs (guestrv_cases vector=<level>), 128
# harts a seed. A seed succeeds when GuestRV's C print equals its Lean gold and sail-riscv and Spike agree with that
# gold at every hart's trap. The level's planted defect (GuestRV.Defect, printed to C) runs the same seeds and must be
# refused by the judge on every one, or the level's result does not count: a check that cannot see a broken vl, mask,
# subtract, shift, compare, reduction, stride, remainder, widening sign or rounding mode cannot vouch for a correct one.
#
#   guestrv_frontier.sh <out-dir> [level...]     levels: config load-store arith shift compare reduce memory-modes
#                                                       multiply-divide widen-narrow fixed-point carry mask
#
# FIRST_SEED (default 1) starts the 8 seeds elsewhere: seeds 9 to 16 are the same situations with new programs.
#
# Tools from the environment: SAIL, SPIKE, DTC as for guestrv_proof.sh; gcc. Prints a line per level, then
# FRONTIER_CALIBRATED when every level's defect was found 8 of 8, or FRONTIER_UNCALIBRATED.
set -euo pipefail
out=$(mkdir -p "${1:?out dir}" && cd "$1" && pwd); shift
levels=("$@")
[ ${#levels[@]} -gt 0 ] || levels=(config load-store arith shift compare reduce memory-modes multiply-divide widen-narrow fixed-point carry mask)
here=$(cd "$(dirname "$0")" && pwd)
: "${SAIL:?}" "${SPIKE:?}" "${DTC:?}"
export PATH="$DTC:$PATH" SAIL SPIKE

(cd "$here/lean" && lake build guestrv_emit > /dev/null)
emit="$here/lean/.lake/build/bin/guestrv_emit"
cp "$here"/host/* "$out/"
cd "$out"
gcc -O2 -o guestrv_cases guestrv_cases.c
mkdir -p prints
./guestrv_cases prints/cases.bin 1 2 10 loops
"$emit" prints prints/cases.bin > /dev/null
# guestrv_cpu.c includes guestrv_gen.c from its own directory, so each print gets a directory of its own.
for print in prints/guestrv_gen.c prints/guestrv_defect_*.c; do
	name=$(basename "$print" .c)
	mkdir -p "runner-$name"
	cp guestrv_cpu.c common.h guestrv_cases.h "runner-$name/"
	cp "$print" "runner-$name/guestrv_gen.c"
	gcc -O2 -Wno-parentheses-equality -o "runner-$name/guestrv_cpu" "runner-$name/guestrv_cpu.c"
done

defectOf() {
	case $1 in
	config) echo vl_off_by_one ;; load-store) echo mask_ignored ;; arith) echo swapped_subtract ;;
	shift) echo shift_right_kinds_swapped ;; compare) echo unsigned_less_than ;; reduce) echo reduction_without_scalar ;;
	memory-modes) echo stride_ignored ;;
	multiply-divide) echo remainder_sign_from_divisor ;;
	widen-narrow) echo signed_widening_zero_extends ;;
	fixed-point) echo rounding_mode_ignored ;;
	carry) echo carry_in_ignored ;;
	mask) echo iota_inclusive ;;
	esac
}

# seed <level> <seed>: one line "<level> <seed> <success 0|1> <defect found 0|1> <detail>".
seed() {
	local level=$1 seed=$2 set="$1-$2" success=1 found=0 detail=""
	mkdir -p "$set"
	./guestrv_cases "$set/cases.bin" "$seed" 128 1000 "vector=$level"
	if ! "$emit" "$set" "$set/cases.bin" > "$set/emit.txt" 2>&1; then
		echo "$level $seed 0 0 the gold refused the cases: $(grep FAIL "$set/emit.txt")"
		return
	fi
	runner-guestrv_gen/guestrv_cpu "$set/cases.bin" > "$set/path-c.txt"
	if ! diff -q "$set/gold.txt" "$set/path-c.txt" > /dev/null; then
		success=0
		detail="C print differs from the gold; "
	fi
	if ! python3 guestrv_isa_check.py "$set/cases.bin" "$set" "$set/isa" "$SAIL" "$SPIKE" sail-rv64iv.json \
		> "$set/judge.txt"; then
		success=0
	fi
	detail+="$(grep differences "$set/judge.txt" | cut -d';' -f1)"
	mkdir -p "$set/defect"
	"runner-guestrv_defect_$(defectOf "$level")/guestrv_cpu" "$set/cases.bin" "$set/defect" > /dev/null
	if ! python3 guestrv_isa_check.py "$set/cases.bin" "$set/defect" "$set/defect/isa" "$SAIL" "$SPIKE" \
		sail-rv64iv.json quiet > "$set/defect/judge.txt"; then
		found=1
	fi
	echo "$level $seed $success $found $detail"
}
export -f seed defectOf
export emit

for level in "${levels[@]}"; do
	for s in $(seq "${FIRST_SEED:-1}" $((${FIRST_SEED:-1} + 7))); do echo "$level $s"; done
done | xargs -P "$(nproc)" -L 1 bash -c 'seed "$0" "$1"' > results.txt
sort -k1,1 -k2,2n results.txt -o results.txt

calibrated=1
for level in "${levels[@]}"; do
	successes=$(awk -v l="$level" '$1 == l && $3 == 1' results.txt | wc -l)
	found=$(awk -v l="$level" '$1 == l && $4 == 1' results.txt | wc -l)
	regret=$(python3 -c "print(f'{(1 if $successes >= 1 else 0) - $successes / 8:.3f}')")
	[ "$found" -eq 8 ] || calibrated=0
	echo "level $level: success $successes/8, regret $regret, defect $(defectOf "$level") found $found/8"
done
awk '$3 == 0 {print "  failed: " $0}' results.txt
if [ "$calibrated" -eq 1 ]; then echo FRONTIER_CALIBRATED; else echo FRONTIER_UNCALIBRATED; fi
