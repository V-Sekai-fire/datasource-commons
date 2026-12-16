# RFD66606-5015 — fastest RISC-V guest featureset that stays bit-perfect

**Question (owner):** find the fastest RISC-V guest featureset that stays bit-perfect (deterministic)
for hidama's use cases. Treat the featureset like an **adjustable fighter-pilot seat**: run a
preflight that sweeps the determinism knobs and only fails a cell when *no* adjustment can reach
bit-perfect. Bias toward the **richest** featureset that still holds, per tier.

## The engine the authoritative path actually uses is flowrv, not libriscv

This is the framing correction that organises everything below.

| Tier | Engine | Determinism comes from | Featureset today |
|---|---|---|---|
| **Authoritative** (cross-replica agreement) | **flowrv** (5010): an RV64 interpreter written as a **Flow ACTOR**, run under FDB **Sim2** | *free* — Sim2 orders every instruction step, every ECALL-`wait()`, every `yield()` slice. No interp-vs-JIT gap (there is no JIT), no `-ffp-contract` dance for integer code | **RV64I**, register-only (`FlowRV.actor.cpp`) |
| **Bit-perfect client** (MuJoCo-like) | libriscv **clang→.so JIT** (fast), pinned | the JIT being bit-identical to the libriscv interpreter — which needs the seat adjustments below | rv64gc hardware f64 |
| **Throwaway prediction** | libriscv JIT, anything | not required | rv64gc(v), fast-math, max speed |

flowrv's determinism is structural: the interpreter is ordinary Flow C++ (`step()` is a plain
`switch`; the ECALL boundary is literally `wait(delay(0))`; a cooperative slice every 64 instructions
is `wait(yield())`), so Sim2 serialises it and a seed reproduces it exactly (5010 PASSED, both runs
`Report=Expect=11139`). The pinned-toolchain / `-ffp-contract` discipline that 5009 leaned on is a
**JIT** concern and therefore a **client-tier** concern; it does not bind the authoritative path.

Because we cannot rebuild `fdbserver`-with-FlowRV here (the running fdbserver build and
`~/fdb-insim-build` are off-limits, and a fresh build would compete heavily), the **flowrv featureset
ladder is analysed from its code + the host-interpreter FP evidence**, and the numbers in the Pareto
table are measured on the libriscv harness, which is used two ways, each labelled: (1) its
**interpreter** is a structural stand-in for flowrv's host-C++ interpreter (same fetch-decode-execute
shape), so its FP determinism behaviour transfers; (2) its **JIT** is the actual client-tier engine.

## Preflight (the adjustable seat) — knobs and verdicts

Knobs, richest-first: **featureset** `rv64i → imac → gc → gcv`; **fp-contract** (`off` kills the
FMA fusion that is the usual hard-float non-determinism); **fast-math** (`off`, no reassociation);
**rounding** (default round-to-nearest-even, **no FTZ/DAZ** — never set); **reduction order**
(ordered, not tree); **VLEN** (pinned, 256-bit). A cell fails only when a *needed knob does not
physically exist on this stack* (e.g. libriscv cannot execute f64 vectors — no adjustment fixes a
missing emulator feature; and no soft-float double runtime exists on this desk).

## Pareto table

Measured on the libriscv harness (clang 21.0.0, libriscv `0d897923` built `RISCV_EXT_V=ON`,
binary-translation ON, libtcc OFF, VLEN 256-bit). Throughput as wall-time for the whole run
(lower = faster); `speedup` = interp_ms / jit_ms. "same-host" = interp hash ≡ JIT hash ≡ JIT-rerun
hash over the **whole trajectory**. "cross-host" = the JIT trajectory is invariant when the host
compile is rebuilt four ways (host `-ffp-contract` fast/off, `-O0`, `-O3 -march=native`); for the
authoritative/interpreter path it is the IEEE-754 correctly-rounded argument.

| Workload | Featureset / seat | interp ms | JIT ms | speedup | bit-perfect same-host | cross-host |
|---|---|--:|--:|--:|:--:|:--:|
| **A** authoritative tick (integer) | rv64i (soft mul/div) | 534 | 53 | 10.1× | **Y** | **Y** (integer) |
| **A** | **rv64imac** | **25** | **1.6** | 15.9× | **Y** | **Y** (integer) |
| **A** | rv64gc | 27 | 1.5 | 17.6× | **Y** | **Y** (integer) |
| **A** | rv64gcv | 25 | 1.8 | 13.7× | **Y** | **Y** (integer) |
| **B** physics (double) | **rv64gc, contract=off** | 3.5 | 0.6 | 5.6× | **Y** | **Y** (host-invariant ×4) |
| **B** | rv64gc, contract=default | 3.5 | — | — | **N** (27 `fmadd.d`) | N |
| **B** | rv64gc, contract=fast | 3.2 | — | — | **N** (27 `fmadd.d`) | N |
| **B** | rv64i / rv64imac (soft-float f64) | — | — | — | **UNAVAILABLE** | — |
| **C** matmul/reduction (double) | **rv64gc, ordered, contract=off** | 50 | 13 | 3.9× | **Y** | **Y** |
| **C** | rv64gc, fast-math (unordered) | 46 | — | — | **N** (JIT≠interp) | N |
| **C** | rv64gcv **f64** | — | — | — | **UNAVAILABLE** (libriscv traps) | — |
| **C** | rv64gcv **f32** | — | — | — | **UNAVAILABLE** (libriscv traps) | — |

Integer workload A produces the **same trajectory hash on every featureset** (`b53fa2fd…`) — integer
is bit-identical by construction, the ABI/featureset only changes speed.

## What the measurements establish

1. **`-ffp-contract=off` is load-bearing for any hardware-float JIT path — not optional.** With it,
   workload B's guest emits zero fused-FMA opcodes and interp ≡ JIT ≡ JIT-rerun (`e32313e7…`). The
   instant the guest emits `fmadd.d` (clang's *default* `-O2` already does: 27 of them, and
   `-ffp-contract=fast` likewise), **interp ≠ JIT** (`e323…` vs `2daf…`). Root cause, confirmed in
   libriscv source: the interpreter computes `FMADD.D` as a truly fused `std::fma` (one rounding)
   while the JIT emits literal `a*b + c` C (`tr_emit.cpp:1754`) that the host compiler rounds its own
   way. So 5009's no-flag build was *fragile* — it passed only because its particular guest's fused
   sites happened to agree; the robust rule is **pin `-ffp-contract=off`** on every hardware-float
   JIT guest. (It does not bind flowrv, which has no JIT.)

2. **Hardware float stays bit-perfect cross-host once contraction is pinned.** The contract=off
   workload-B trajectory is byte-identical across four different host code-generations (host
   fp-contract fast/off, `-O0`, `-O3 -march=native`) and equals the interpreter. Scalar f64
   `+ − × ÷ √` are correctly-rounded per IEEE-754, so they are host-independent; the only escapes are
   FMA contraction (pinned off) and libm transcendentals (avoided — `det_sqrt` is a fixed-iteration
   Newton in pure arithmetic). A literal second-silicon run is the remaining unproven gate.

3. **The V extension is unavailable on this stack** — and no knob fixes it. libriscv's RVV is a
   partial, non-spec stub: **f32-only** (every op uses `rvv.f32()`; there is no f64 lane path), with a
   **fixed 256-bit VLEN**, and `VFREDUSUM`/`VFREDOSUM` both fall through to the *same* sequential loop
   that ignores `vl` and sums `vs1[i]+vs2[i]` (`rvv_instr.cpp:164`). A real f64 vector workload traps
   (`Unimplemented instruction`, 14 f64 RVV opcodes); the autovectorised f32 build traps on
   `Unsupported memory load type`. rv64gcv therefore collapses to its rv64gc scalar build today.

4. **Reductions are the scalar FP hazard too.** `-ffast-math` lets clang reassociate the matmul
   reduction and add FMAs; the JIT then diverges from the interpreter (`2ff7…` vs `51d8…`). Ordered
   (plain `-O2 -fno-fast-math`) keeps the reduction sequential and bit-perfect. If V ever works,
   `vfredosum` (ordered) must be used over `vfredusum` (unordered) for the same reason.

5. **The M extension is the cheapest big win for the integer/authoritative path.** Workload A on
   rv64i (soft `__muldi3`/`__divdi3`) is ~21× slower in the interpreter than rv64imac (534 ms vs
   25 ms). flowrv is RV64**I** today and the authoritative tick is integer — adding **M** is the
   single highest-value featureset step for it.

## Soft-float double is genuinely unavailable here (and should stay GPL-free when it lands)

rv64i/rv64imac + double needs `__adddf3`/`__muldf3`/`__subdf3`/…; **no such runtime exists on this
desk** — both on-drive `libgcc.a` (gcc 13 and 14) are lp64d (hardware-float) and ship none of the
soft-float double cores, and there are no compiler-rt riscv64 builtins. So soft-float B/C cannot be
built here; this confirms 5009/5004's note rather than faking a result. Soft-float is pure integer
code and therefore deterministic by construction (RFD66606-5002/5004) regardless of who ships it —
workload A proves the principle: a tiny permissive `softint.c` of integer `__muldi3`/`__divdi3` lets
rv64i link and run bit-perfect.

**Keep the guest userland GPL-free by sourcing it from the BSDs (and the permissive set), not
`libgcc`/glibc.** The target is **riscv64 + linux64 ELF**, so this is a *source*, not a binary,
question: a FreeBSD ELF cannot run under a Linux-syscall VM (different syscall ABI), but the BSDs'
code is BSD-licensed and compiles fine for `riscv64-linux`. The clean permissive stack:
- **soft-float builtins** → **LLVM compiler-rt** (Apache-2.0-with-LLVM-exception) or **Berkeley
  SoftFloat** (BSD-3-Clause), in place of GPL `libgcc`;
- **libm** (sqrt + transcendentals) → **FreeBSD `lib/msun`** (BSD) — FreeBSD is a tier-1 riscv64
  platform, so its `msun` is real and maintained;
- **libc** → **musl** (MIT, native Linux ABI) or a BSD libc built for Linux, in place of LGPL glibc.

**Determinism bonus from pinning a BSD libm.** Transcendental rounding is the classic cross-replica
non-determinism source, which is why 5009 avoided libm by precomputing `sin`/`cos`. Vendoring **one**
permissive libm (e.g. FreeBSD `msun`) *into the guest* and content-addressing it upgrades that from
"avoid libm" to "pin one libm": every replica then computes `sin`/`cos`/`exp`/`sqrt` to the same bits
because they all run the same audited BSD implementation, not the host's. That makes transcendentals
a deterministic, auditable part of the authoritative guest instead of a hazard — the same
"pin-the-implementation" discipline this spike applies to `-ffp-contract`, extended to libm.

## SMP / true multi-hart

**Deterministic on the Flow path, by the same mechanism that makes a single hart deterministic.** A
multi-hart flowrv is N interpreter actors over shared guest memory; **Sim2 orders every step of every
hart**, so the interleaving is seed-reproducible and bit-perfect — true multi-hart is doable on the
authoritative tier. Inter-hart ordering must go through deterministic primitives (the **A** extension
atomics / futex, which the interpreter realises in C++, not host threads). This is the opposite of
libriscv's true multi-hart (`RISCV_MULTIPROCESS`), which runs harts as **racing OS threads** — not
exposed in this fork's `machine.hpp`, and non-deterministic by nature, so it belongs only to the
throwaway tier. (libriscv's cooperative *guest* threads — `posix/threads.cpp`, a userspace
`suspend_and_yield`/`yield_to` scheduler on one hart — are deterministic but are not real SMP.)

## Recommendation — fastest bit-perfect featureset per tier

- **Authoritative (flowrv, cross-replica agreement): `rv64imac`, integer/`lp64`, no hardware float.**
  Integer is bit-identical on every host and every featureset; Sim2 gives determinism for free; **M**
  buys ~21× over soft mul/div and **A** gives deterministic multi-hart atomics. Keep hardware float
  *off* this path — float is the only thing that would import the cross-host contraction hazard, and
  FDB's simulation already distrusts it. If float is unavoidable, it must be soft-float (permissive,
  integer-lowered) or the whole fleet pinned `-ffp-contract=off`. **Multi-hart rv64imac is the
  headline authoritative target** and is deterministic under Sim2. (Add M/A/C to flowrv; it is RV64I
  today.)
- **Bit-perfect client (MuJoCo-like): `rv64gc` hardware f64, pinned `-ffp-contract=off -fno-fast-math`,
  round-to-nearest, no FTZ/DAZ.** Measured bit-perfect same-host *and* host-code-gen-invariant;
  ~5–6× JIT speedup. This is the fastest featureset that holds, and the seat adjustment that makes it
  hold is exactly fp-contract=off. Hardware float here is the right call (soft-float would be ~10–50×
  slower *and* has no runtime on-desk).
- **Throwaway prediction: `rv64gc` + libriscv JIT, fast-math allowed, V skipped.** Maximise speed;
  determinism not required. rv64gcv gives nothing today (libriscv RVV can't execute real vector code).

**Richest-that-holds, in one line:** authoritative → **rv64imac integer** (float withheld on
purpose, multi-hart OK); bit-perfect client → **rv64gc f64 with fp-contract pinned off**; vectors
(**rv64gcv**) → not yet — the emulator's V is a non-functional stub, so it is future work on both
flowrv (write a deterministic `vfredosum`-ordered vector interpreter) and libriscv (fix f64 + the
reduction).

## Lesson from the Erlang/BEAM JIT (BeamAsm)

Two things the BEAM runtime got right bear directly on this spike:

1. **Deterministic, per-module, load-time native emission closes the FMA gap.** BeamAsm (OTP 24+)
   translates each BEAM module to native code at load with **asmjit**, directly and deterministically
   — no profiling, no speculative tiering, no shelling out to a C compiler. The interp-vs-JIT
   divergence this spike measured (finding 1) exists *precisely because* libriscv takes the opposite
   approach: it emits **C** and defers floating-point instruction selection to the host `clang`, so
   `FMADD.D` becomes a textual `a*b + c` whose rounding the host compiler decides. A BeamAsm-style
   **direct emitter that pins the FP opcode** (emit a real fused FMA, or a non-fused mul+add,
   consistently — the emitter's choice, not the host compiler's) would make the client-tier JIT
   bit-identical to the interpreter *without* relying on the `-ffp-contract=off` guest discipline.
   That is the recommended direction if the libriscv client JIT is kept: emit native (or at minimum
   compile the emitted C with FP flags pinned in libriscv's translator, via its `CFLAGS` hook), rather
   than trusting the host compiler's defaults.

2. **Reduction-counting is the right deterministic metering primitive, and we already use it.** BEAM
   preempts by a per-process **reduction budget**, not wall-clock — which is exactly flowrv's
   `instrs % 64 → wait(yield())` slice and 5002's instruction-budget suspend/resume. This is what
   makes fair scheduling and multi-hart interleaving *deterministic* rather than timing-dependent, and
   it is the same mechanism that makes the Sim2 multi-hart story above hold. BEAM is the existence
   proof that a reduction-metered, deterministically-JITed register machine scales in production.

(Architectural guidance, not benchmarked here.)

## Scope — measured vs analysed

- **Measured here:** the full workload×featureset matrix on the libriscv harness (determinism hashes,
  interp/JIT throughput, the fp-contract and fast-math levers, the cross-host host-invariance probe,
  the rv64gcv traps, the M-extension speedup). Evidence in `evidence/`.
- **Analysed from code, not run:** the flowrv featureset ladder and the multi-hart determinism claim
  (grounded in `5010-flowrv/FlowRV.actor.cpp` + Sim2's ordering guarantee + finding 2's host-FP
  evidence). Running them needs an `fdbserver`-with-FlowRV rebuild, deliberately avoided so as not to
  compete with the in-progress fdbserver build.
- **Remaining unproven gate:** a literal cross-silicon (second physical host / different ISA) run of
  the hardware-float client path. The host-invariance probe is the strongest proxy available here.

## Reproduce

```
LIBRISCV_DIR=/mnt/fire/6-datasource/libriscv ./build.sh   # libriscv (RVV on) + host harness
./preflight.sh                                            # the adjustable-seat sweep -> evidence/matrix.txt
```

Files: `guest_a.c` (A, integer), `guest_b.c` (B, double physics + Newton `det_sqrt`), `guest_c.c`
(C, matmul/reduction; `-DUSE_F32` for the vector attempt), `guest_common.h`, `softint.c` (permissive
integer soft mul/div for rv64i), `host.cpp` (trajectory hash + timing), `preflight.sh`, `build.sh`.
Evidence: `evidence/matrix.txt` (the full run), `evidence/opcodes.txt` (opcode/trap proofs).
