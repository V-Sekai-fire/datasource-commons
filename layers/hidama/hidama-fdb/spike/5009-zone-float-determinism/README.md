# RFD66606-5009 — zone-guest float determinism under the JIT

**Question (owner):** can we run the Godot zone directly as a stored-proc guest and have it stay
deterministic? The zone does double-precision math; the ecosystem builds guests at double
(hardware F/D, RFD 2391/2494). Is a **hardware-float** guest bit-identical under libriscv's
interpreter and its JIT — i.e. "if we're careful, is it deterministic"?

## Result (2026-11-29) — `SPIKE PASSED`, hardware float is interp ≡ JIT here

A representative double-math zone tick (`zone_guest.c`: integrate under gravity, rotate with the
FMA-prone `a*b - c*d`, divide, accumulate; 20000 steps) built **hardware-float** (`rv64gc/lp64d`,
9 F/D opcodes), run under the libriscv interpreter and the **clang→.so JIT**:

```
result bits: interp=c1c050524203b421  jit=c1c050524203b421  jit2=c1c050524203b421  (value=-547398788.0289346)
jit active: yes
  [PASS] binary translation (JIT) was active
  [PASS] interpreter == JIT: double result is bit-identical
  [PASS] JIT run is reproducible
```

So within **one pinned libriscv + one pinned set of clang codegen flags**, the guest's F/D math is
bit-identical across the interpreter and the JIT, and two JIT runs trivially agree (same `.so`).
Hardware float — fast — is a viable deterministic stored-proc guest. No hand-written fixed-point,
no soft-float needed.

## "If we're careful" — the conditions this depends on

This is interp ≡ JIT for one guest with one clang version + flag set. It is **not** guaranteed
across a toolchain change: the live hazard is `-ffp-contract` fusing `a*b - c*d` into an FMA (one
rounding) in the emitted `.so` while the interpreter does two roundings. "Careful" = the design's
**pin the AOT toolchain** plus, to be safe, forcing `-ffp-contract=off` and no fast-math into
libriscv's translator flags. The belt-and-suspenders alternative is a **soft-float** guest
(`rv64imac/lp64`): integer-only, deterministic regardless of FP flags (see 5002/5004), but ~10–50×
slower and needing a soft-float runtime the on-drive riscv64 sysroot does not ship (its `libgcc` is
`lp64d`).

## Run

```
LIBRISCV_DIR=/path/to/libriscv ./build.sh
```

Builds libriscv with binary translation + **libtcc OFF** (the clang-`.so` backend; libtcc's
in-process JIT is SELinux-W^X-blocked on Fedora), cross-compiles the guest hardware-float, and runs
interp vs JIT. Needs clang, `ld.lld`, cmake, ninja.

## Scope

Proves hardware-float interp ≡ JIT for a representative guest in the pinned build, and frames the
toolchain-pinning condition. Does **not** prove robustness across clang bumps (pin + a CI parity
gate would), nor run the actual Godot/godot-sandbox zone guest (this is a stand-in with the same
F/D-opcode and double-ABI shape). Composes with R1 (5002, suspend/resume) toward the stored-proc
game-sim.
