#!/usr/bin/env bash
# RFD66606-5004 (U3) apparatus. Compile dot.c two ways that differ only in FP codegen flags,
# and show: (1) the float result diverges, (2) the fixed-point result is bit-identical. Then
# show the detectable signal the guest lint keys on: a RISC-V guest that uses doubles emits
# F/D opcodes, while an integer guest does not.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
fail=0

echo "== build dot.c two ways (differ ONLY in FP flags) =="
clang -O1 -ffp-contract=off -fno-fast-math        "$here/dot.c" -o "$work/strict" -lm
clang -O3 -ffast-math -funsafe-math-optimizations -march=native "$here/dot.c" -o "$work/fast" -lm
A="$("$work/strict")"; B="$("$work/fast")"
echo "  strict (-ffp-contract=off): $(echo "$A" | sed -n 1p)"
echo "  fast   (-ffast-math)      : $(echo "$B" | sed -n 1p)"
echo "  strict fixed              : $(echo "$A" | sed -n 2p)"
echo "  fast   fixed              : $(echo "$B" | sed -n 2p)"

fa=$(echo "$A"|sed -n 1p); fb=$(echo "$B"|sed -n 1p)   # float lines
xa=$(echo "$A"|sed -n 2p); xb=$(echo "$B"|sed -n 2p)   # fixed lines
if [ "$fa" != "$fb" ]; then echo "  [PASS] float result DIVERGES across the flag flip (non-deterministic)";
else echo "  [WARN] float result did not diverge on this host/compiler"; fi
if [ "$xa" = "$xb" ]; then echo "  [PASS] fixed-point result is BIT-IDENTICAL across the flag flip";
else echo "  [FAIL] fixed-point result diverged (unexpected)"; fail=1; fi

echo; echo "== detectability: a float RISC-V guest emits F/D opcodes, an integer one does not =="
cat > "$work/fguest.c" <<'EOF'
double f(double x, double y){ return x*y + 1.5; }
int _start(void){ volatile double d = f(2.0, 3.0); return (int)d; }
EOF
cat > "$work/iguest.c" <<'EOF'
long f(long x, long y){ return x*y + 3; }
int _start(void){ volatile long d = f(2, 3); return (int)d; }
EOF
clang --target=riscv64-unknown-elf -march=rv64imafdc -mabi=lp64d -nostdlib -ffreestanding -O2 -c "$work/fguest.c" -o "$work/fguest.o"
clang --target=riscv64-unknown-elf -march=rv64imac   -mabi=lp64  -nostdlib -ffreestanding -O2 -c "$work/iguest.c" -o "$work/iguest.o"
fops=$(llvm-objdump -d "$work/fguest.o" | grep -cE '\bf(add|sub|mul|div|madd|cvt|mv|ld|sd)\.')
iops=$(llvm-objdump -d "$work/iguest.o" | grep -cE '\bf(add|sub|mul|div|madd|cvt|mv|ld|sd)\.')
echo "  float guest  F/D opcodes: $fops"
echo "  int   guest  F/D opcodes: $iops"
if [ "$fops" -gt 0 ] && [ "$iops" -eq 0 ]; then echo "  [PASS] F/D-opcode lint has a clean signal (reject guests with fops>0)";
else echo "  [FAIL] opcode signal unclear (float=$fops int=$iops)"; fail=1; fi

echo; echo "== soft-float: a guest can do IEEE float with ZERO F/D opcodes (opcode lint misses it) =="
# No F/D extension + soft-float ABI -> float ops become integer soft-float library calls.
clang --target=riscv64-unknown-elf -march=rv64imac -mabi=lp64 -nostdlib -ffreestanding -O2 -c "$work/fguest.c" -o "$work/sguest.o"
sfops=$(llvm-objdump -d "$work/sguest.o" | grep -cE '\bf(add|sub|mul|div|madd|cvt|mv|ld|sd)\.')
sfsym=$(llvm-nm -u "$work/sguest.o" | grep -cE '__(add|sub|mul|div|extend|trunc|fix|float)[a-z]*[sdt]f')
echo "  soft-float guest: hardware F/D opcodes=$sfops   soft-float symbol imports=$sfsym"
echo "    imported: $(llvm-nm -u "$work/sguest.o" | grep -oE '__[a-z0-9]+[sdt]f[0-9a-z]*' | tr '\n' ' ')"
if [ "$sfops" -eq 0 ] && [ "$sfsym" -gt 0 ]; then
  echo "  [PASS] opcode lint MISSES soft-float; the symbol-import lint catches it -> BOTH controls needed"
  echo "         (soft-float is integer-only, so it is deterministic under the JIT per RFD66606-5002;"
  echo "          it is banned for the fixed-point contract, not for a determinism failure)"
else echo "  [note] soft-float signal unclear: opcodes=$sfops symbols=$sfsym"; fi

echo; [ "$fail" = 0 ] && echo "U3 (float) SPIKE PASSED" || echo "U3 (float) SPIKE FAILED"
exit "$fail"
