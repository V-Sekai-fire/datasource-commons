#!/bin/sh
# spike 5040 gate -- modelled on spike 5004/5009 (float vs fixed-point determinism).
# The integer decode must be byte-identical across every compiler and opt level;
# the float control (the planted control) must NOT be. A control that stayed
# identical would mean the harness cannot see nondeterminism.
set -eu
cd "$(dirname "$0")"
src=phase_decode.cpp
out=$(mktemp -d)
builds="g++:-O0 g++:-O2 g++:-O3,-ffast-math clang++:-O0 clang++:-O2 clang++:-O3,-ffast-math"

fp_list=""; flt_list=""
for b in $builds; do
	cc=${b%%:*}; flags=$(echo "${b#*:}" | tr ',' ' ')
	command -v "$cc" >/dev/null 2>&1 || { echo "skip $cc (absent)"; continue; }
	bin="$out/$(echo "$b" | tr ':,/ ' '____')"
	$cc -std=c++17 $flags "$src" -o "$bin"
	res=$("$bin")
	fp=$(echo "$res"  | awk '/^FP /{print $2}')
	flt=$(echo "$res" | awk '/^FLT/{print $2}')
	printf '%-28s FP=%s FLT=%s\n' "$b" "$fp" "$flt"
	fp_list="$fp_list $fp"; flt_list="$flt_list $flt"
done

uniq_fp=$(echo $fp_list  | tr ' ' '\n' | sort -u | wc -l)
uniq_flt=$(echo $flt_list | tr ' ' '\n' | sort -u | wc -l)
echo "--- distinct FP digests: $uniq_fp (want 1)   distinct FLT digests: $uniq_flt (want >1) ---"
if [ "$uniq_fp" = 1 ] && [ "$uniq_flt" -gt 1 ]; then
	echo "PASS: integer decode is build-invariant; float control diverges (control fails, as it must)"
	rm -rf "$out"; exit 0
else
	echo "FAIL: uniq_fp=$uniq_fp uniq_flt=$uniq_flt"
	rm -rf "$out"; exit 1
fi
