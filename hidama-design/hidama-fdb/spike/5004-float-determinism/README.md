# RFD66606-5004 — U3: float vs fixed-point determinism

Evidence for the guest determinism controls in `docs/design/stored-procs-under-flow-engine.md`:
**ban floats in guest logic, trap F/D opcodes, pin the AOT toolchain (`-ffp-contract=off`, no
fast-math).** Reproduces existential-unknowns' "FP diverges from a single `-ffp-contract` flip".

## Apparatus

`run.sh`:
1. Compiles `dot.c` twice, differing **only** in FP flags (`-O1 -ffp-contract=off -fno-fast-math`
   vs `-O3 -ffast-math -march=native`), and compares the float reduction (expect divergence) and
   the integer/fixed-point reduction (expect bit-identical).
2. Cross-compiles a float RISC-V guest and an integer one, and counts F/D opcodes via
   `llvm-objdump` — the signal a guest-ELF lint keys on.

Needs clang + `llvm-objdump` (RV64 cross-compile). No FDB build.

## Result (2026-11-29) — `U3 (float) SPIKE PASSED`

```
strict (-ffp-contract=off): float dot = 10000.000000018848  bits=40c388000000287a
fast   (-ffast-math)      : float dot = 10000.000000001177  bits=40c3880000000287
strict/fast fixed         : 9758354334600  (identical)
float guest F/D opcodes: 3     int guest F/D opcodes: 0
```

- Float result **diverges** between the two builds (different binary64 bit patterns) — a guest
  that computes in float is non-deterministic across toolchain/flag changes, which breaks the
  bounded-replay paths (OCC retry, failover re-derivation).
- Fixed-point result is **bit-identical** — the integer path is immune, so "fixed-point only" is
  load-bearing, not stylistic.
- A float guest emits F/D opcodes (`fmul.d`/`fadd.d`/…); an integer guest emits none — so
  "reject a guest ELF that uses F/D opcodes or imports float/libm" is a clean, mechanical lint.

## Soft-float: does the JIT stay deterministic if the guest uses standard-library soft-floats?

**Yes — soft-float is deterministic under the JIT, but the opcode lint alone will not catch it.**
A guest compiled without the F/D extension turns float ops into integer soft-float library calls
(`__adddf3`, `__muldf3`, `__fixdfsi`, …). Those routines are strict IEEE-754 implemented in pure
integer arithmetic — no hardware rounding mode, no FMA contraction, none of the things that
diverged above — so, being integer-only, they inherit the bit-identical interpreter≡JIT
reproducibility proven in RFD66606-5002. It "works".

The catch: a soft-float guest shows **0 F/D opcodes** yet **imports soft-float symbols**
(measured: `__adddf3 __fixdfsi __muldf3`). So the opcode lint silently passes it; the design's
second control — **reject a guest ELF importing float/libm symbols** — is what catches it. Both
controls are needed. (Soft-float is still banned in guest logic, but for the fixed-point contract
and its speed, not because it breaks determinism.)

## Scope

Shows why the controls are needed and that they are enforceable. Does **not** run a guest under
the FDB simulator with BUGGIFY (U3's remaining half — needs the Flow engine + stored-proc layer).
Does not cover libm/transcendental nondeterminism beyond opcode detection.
