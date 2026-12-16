#!/usr/bin/env bash
# RFD66606-5015 — the "adjustable fighter-pilot seat" preflight.
#
# For each (workload x featureset) we do NOT pass/fail on a fixed build. We SWEEP the determinism
# knobs (the seat adjustments) and report the configuration that reaches bit-perfect, failing a cell
# only when NO adjustment can (a knob that physically does not exist on this emulator/desk).
#
# Seat adjustments (knobs):
#   featureset : rv64i | rv64imac | rv64gc | rv64gcv   (richest-first bias)
#   fp-contract: off (no FMA fusion)   <- the load-bearing one for hardware float
#   fast-math  : off (-fno-fast-math, no reassociation)
#   rounding   : default round-to-nearest-even, no FTZ/DAZ (freestanding default; we never set them)
#   reduction  : ordered (clang keeps FP reductions sequential unless fast-math reorders them)
#   VLEN       : pinned at build (libriscv RISCV_EXT_VECTOR, 256-bit) for any vector attempt
#
# Needs: ./host and the riscv clang toolchain. Run ./build.sh first.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
H="$here/host"; OUT="${OUT:-$here/evidence}"; TMP="${TMPDIR:-/tmp}/5015"; mkdir -p "$OUT" "$TMP"
CF="--target=riscv64-unknown-elf -nostdlib -ffreestanding -fno-pic -static -Wl,--entry=_start -fuse-ld=lld"
PIN="-ffp-contract=off -fno-fast-math"     # the pinned-seat FP knobs
export CC=clang

# try_cell <label> <march> <mabi> <optflags> <extra-src> <guest.c> : build+run (exit 0 == bit-perfect)
try_cell() {
  local label="$1"; local march="$2"; local mabi="$3"; local opt="$4"; local src="$5"; local guest="$6"
  local elf="$TMP/${label//[^A-Za-z0-9]/_}.elf"
  if ! clang $CF -march="$march" -mabi="$mabi" $opt "$here/$guest" $src -o "$elf" 2>"$TMP/err"; then
    echo "RESULT label=$label BUILD_FAILED reason=\"$(head -1 "$TMP/err")\""; return 2; fi
  "$H" "$elf" "$label"
}

echo "==================== WORKLOAD A — authoritative tick (integer) ===================="
try_cell A/rv64i    rv64i    lp64  "-O2 $PIN" "$here/softint.c" guest_a.c
try_cell A/rv64imac rv64imac lp64  "-O2 $PIN" ""                guest_a.c
try_cell A/rv64gc   rv64gc   lp64d "-O2 $PIN" ""                guest_a.c
try_cell A/rv64gcv  rv64gcv  lp64d "-O2 $PIN" ""                guest_a.c

echo "==================== WORKLOAD B — bit-perfect physics (double) ===================="
echo "# seat sweep on rv64gc: show the knob that lands bit-perfect"
try_cell B/rv64gc[contract=off]     rv64gc lp64d "-O2 -ffp-contract=off -fno-fast-math"  "" guest_b.c
try_cell B/rv64gc[contract=default] rv64gc lp64d "-O2"                                   "" guest_b.c
try_cell B/rv64gc[contract=fast]    rv64gc lp64d "-O2 -ffp-contract=fast"                "" guest_b.c
echo "# rv64i / rv64imac double = soft-float: UNAVAILABLE (no soft-float double runtime on desk:"
echo "#   on-drive libgcc is lp64d and lacks __adddf3/__muldf3/__subdf3; no compiler-rt riscv builtins)"

echo "==================== WORKLOAD C — vector/matrix reduction (double) ===================="
try_cell C/rv64gc[ordered,contract=off] rv64gc  lp64d "-O2 -ffp-contract=off -fno-fast-math" "" guest_c.c
try_cell C/rv64gc[fast-math,unordered]  rv64gc  lp64d "-O3 -ffast-math"                       "" guest_c.c
echo "# rv64gcv f64 and f32 below are expected to TRAP (libriscv RVV is a partial f32-only stub):"
try_cell C/rv64gcv_f64                  rv64gcv lp64d "-O3 -ffp-contract=off"                 "" guest_c.c
try_cell C/rv64gcv_f32                  rv64gcv lp64d "-O3 -ffp-contract=off -DUSE_F32"       "" guest_c.c || true

echo "==================== CROSS-HOST PROBE (vary JIT host-compile FP codegen) ===================="
B=$TMP/B_rv64gc_contract_off_.elf
for cfl in "-O2 -ffp-contract=fast" "-O2 -ffp-contract=off" "-O0" "-O3 -march=native"; do
  CFLAGS="$cfl" "$H" "$B" "B_off/host[$cfl]"
done
