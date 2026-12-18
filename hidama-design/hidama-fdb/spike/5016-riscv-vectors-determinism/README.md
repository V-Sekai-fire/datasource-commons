# RFD66606-5016 — the vectors-deferred study: bit-perfect deterministic vectors, per tier

Follow-on to 5015, which found libriscv's RVV is a partial f32-only stub so `rv64gcv` collapsed to
`rv64gc`. This studies the *path* to bit-perfect deterministic vectors across both vector models the
design must cover — **in-core SIMD (RISC-V RVV)** for the guest, and **SIMT (Slang/LeanSlang, GPU)**
for the accelerator — plus the **widening / mixed-precision** shape (narrow data, wide accumulate; the
TPU bf16 pattern). Analysis + small probes, no big build, no commit/push.

## TL;DR / near-term call

**Stay scalar *for now* — but the reason is an implementation gap, NOT a determinism wall.**
Corrected from an earlier draft: bit-perfect and vector speedup are **compatible**. Two findings:

1. **The emulator can't run RVV at all.** libriscv's RVV is a non-functional skeleton: `vsetvli`
   (the mandatory config instruction) *traps*, `vl`/`vtype` are unmodeled (`vtype()` returns 0),
   there is no f64 element path, loads are 32-bit-only, and `vfredusum`/`vfredosum` share one
   non-spec sequential loop. Making it a usable deterministic f64 RVV is a **feature build**
   (estimated below), in both the interpreter and the binary-translator. **This is the real blocker.**
2. **Deterministic vectors DO pay off — determinism means pinned reduction *grouping*, not strictly
   sequential.** A well-loaded host probe (correcting an earlier under-loaded, memory-bound one):
   a strict-sequential accumulator won't vectorize under `-fno-fast-math` (clang can't reassociate),
   but a **pinned N-lane partition reduction** (fixed accumulators combined in fixed order) is both
   **bit-reproducible** (identical hash scalar vs vectorized) **and** vectorizable — **2.48× on a
   compute-bound f64 matmul (230 → 93 ms), bit-identical**, with `-ffp-contract=off -fno-fast-math`.
   The only things determinism forbids are run-to-run-*variable* orderings (`-ffast-math` trees,
   float atomics, **unpinned VLEN**). Pin the lane count across replicas and the grouping is fixed →
   deterministic → and it vectorizes. So there is a real throughput prize behind the emulator gap.

So: scalar-lowered f64 (bit-perfect, measured in 5015) is the right path *today only because the
emulator can't run RVV* — not because vectors are useless; a pinned-partition deterministic vector
reduction is worth ~2.5×+ once V exists. When vectors *are* picked up, two shapes matter more than
"native f64 RVV":

- **Widening / mixed-precision** (§3b): narrow data × narrow → wide accumulate
  (`int16×int16→int32/int64`, `f32×f32→f64`, `bf16×bf16→f32` — the TPU pattern), with an **ordered
  widening reduction** (`vfwredosum`). Integer widening is *exact* → zero determinism hazard and it
  matches the authoritative tick's existing int16 data; float widening keeps lanes narrow (fits
  libriscv) and accumulates wide (precision + determinism). More lanes = the throughput case that
  actually beats scalar.
- **SIMT, not SIMD, for the LeanSlang kernel** (§3c): workload C is a **Slang** kernel
  (`slangc → SPIR-V/Vulkan/Metal/CUDA/C++`) and **must support the SIMT model**. Bit-perfect SIMT =
  the **CPU C++ backend** with ordered reduction + pinned FP (no atomic-accumulate); GPU/TPU SIMT
  (incl. bf16) is the **prediction/throwaway** accelerator and is not cross-device reproducible.

Determinism is always the *reduction order*, whether cross-lane (SIMD), cross-thread (SIMT), or the
scalar accumulator — pin it, and the rest follows.

## 1. libriscv RVV gap (what it implements vs the spec)

Source audit in `evidence/libriscv-rvv-gap.txt`; the load-bearing facts:

| Area | Spec needs | libriscv (rev 0d897923) |
|---|---|---|
| **Config** | `vsetvli/vsetivli/vsetvl` set `vtype`+`vl` | **all three TRAP** (`UNIMPLEMENTED_INSTRUCTION`); `vtype()` hardcoded `0`; no `vl`/SEW/LMUL state |
| **VLEN** | discoverable, `vlenb` | fixed at compile time (`sizeof(VectorLane)`=256-bit here); not a register |
| **Element width** | SEW 8/16/32/64, int+fp | **f32 only** (every fp handler uses `rvv.f32()`); f64 union member unused |
| **Loads/stores** | unit/strided/indexed/segment, all EEW | **VLE32/VSE32 only**; clang's real load form hits the generic 8/16/32/64 scalar loader → throws `"Unsupported memory load type"` |
| **FP ALU** | full | interp: VFADD/VFSUB/VFMUL/VFMADD/VFMACC/VFMV (f32, loop over fixed 8 lanes, **ignores `vl`**) |
| **Reductions** | `vfredosum` ordered, `vfredusum` unordered — distinct | **both fall through to ONE loop** that ignores `vl` and sums `vs1[i]+vs2[i]` (not `vs2`+scalar) — non-spec, unusable |
| **Masking** | `vm`, mask registers | not honored |
| **JIT (binary-translator)** | — | only VFADD.VV/VFMUL.VV/VFADD.VF/VFMUL.VF (f32); everything else → `UNKNOWN_INSTRUCTION` (bails); no vsetvli, vfmacc, reductions, f64, or vector loads |

Because `vsetvli` traps, the FP-ALU and reduction handlers are **dead code** in practice — a
clang-generated RVV sequence dies on its first instruction. 5015's empirical traps confirm it (f64 →
"Unimplemented instruction"; f32 → "Unsupported memory load type" + abort).

### Effort to extend to a usable deterministic f64 RVV

This is a feature, not a patch. Interpreter side:

- **vtype/vl state machine** — implement `vsetvli/vsetivli/vsetvl`: decode SEW/LMUL/`vta`/`vma`,
  compute and store `vl`/`vtype`/`vlenb`, expose them. Touches `rvv_registers.hpp` (add state) and
  `rvv_instr.cpp` (3 handlers). **~1–2 days.**
- **SEW generality incl. f64** — make every load/store/ALU handler honor `vl` and dispatch on SEW
  (8/16/32/**64**), i.e. parameterize the `rvv.f32()` loops over element type, add `rvv.f64()`/`u64`
  paths, and add VLE64/VSE64 (plus at least unit-stride for other EEW). **~3–5 days.**
- **Conformant reductions** — split `vfredosum` (ordered: strict left-to-right over `vl` lanes,
  seeded by `vs1[0]`) from `vfredusum`, for f32 and f64. This is the determinism-critical op. **~1 day.**
- **Masking + the long tail** of ops real code emits (slides, gather, widening, `vfdiv`, `vfsqrt.v`,
  compares, `vmerge`). **~1–2 weeks** to cover what clang's autovectorizer actually generates.

JIT/binary-translator side — **it needs matching changes and they are non-trivial.** The translator
emits C per vector op (today an unrolled per-lane scalar loop for VFADD/VFMUL), and routes vector
loads through a generic scalar loader that rejects `VectorLane`. To support f64 RVV under the JIT you
must: add a `VectorLane`-aware load/store emit path, emit `vl`-bounded (not fixed-lane) loops, and
mirror every new interp op (reductions, vfmacc, vsetvli → emit the vl update). **~1–2 weeks on top of
the interpreter work**, and it must be kept bit-identical to the interpreter (see §2). Total to a
*trustworthy* deterministic f64 RVV across interp+JIT: **~4–6 weeks of focused work**, plus a
differential-test harness. That is why it is deferred rather than done.

## 2. Determinism design for bit-perfect RVV

If RVV were implemented, bit-perfect needs the same three pins as scalar, plus one vector-specific pin:

- **Pinned VLEN.** VLEN must be identical on every replica, or lane counts and therefore reduction
  grouping differ. libriscv already fixes VLEN at compile time (256-bit) — good, but it must be the
  *same* build everywhere, and guests must not special-case on `vlenb`. (Scalable-vector code that is
  VLEN-agnostic in *result* is fine; VLEN-dependent *results* are not.)
- **Pinned reduction order (`vfredosum`, or a pinned-partition tree), never `vfredusum`.** FP add is
  non-associative, so what determinism requires is a *fixed, reproducible grouping* — which is **not**
  the same as strictly sequential. Two legal forms: `vfredosum` (strict left-to-right), or a
  **pinned N-lane partition** (N fixed accumulators combined in a fixed order). §3 shows the partition
  form is the one that both stays bit-identical *and* vectorizes (~2.5×). What is banned is any
  *run-to-run-variable* order: `vfredusum`/tree reductions whose grouping isn't fixed, `-ffast-math`,
  and — critically — an **unpinned VLEN** (a different lane count is a different grouping → different
  bits). Pin VLEN fleet-wide and either reduction form is deterministic.
- **`-ffp-contract=off`, round-to-nearest, no FTZ/DAZ** — same as scalar.

### Does the scalar interp≠JIT FMA hazard also hit vector FMA (`vfmacc`)?

This is the subtle part, and the answer is **the vector case is actually *easier* than scalar**, for
a specific reason:

- **Scalar** `FMADD.D`: the interpreter computes a *truly fused* `std::fma` (one rounding); the JIT
  emits textual `a*b + c` for the host compiler. That asymmetry (fused vs host-decided) is what makes
  scalar interp≠JIT, and why 5015 requires `-ffp-contract=off` to eliminate `fmadd.d` opcodes.
- **Vector** `vfmacc.vv`: the interpreter computes a *plain* `(vs1[i]*vs2[i]) + vd[i]` (NOT
  `std::fma`) — `rvv_instr.cpp:194`. The JIT, when it eventually implements `vfmacc`, would emit the
  *same* textual `a*b + c` per lane. Both sides are then "textual multiply-add compiled by the host,"
  so they agree **iff compiled with the same FP flags** — there is no fused-vs-unfused asymmetry to
  reconcile. The pin that makes them agree is: **compile both the interpreter (`libriscv.a`) and the
  JIT's emitted `.so` with `-ffp-contract=off`** (libriscv's translator honors `CFLAGS`, per 5015).

So vector-FMA is *not* a harder gap than scalar — it is a slightly **easier** one, provided the
`vfmacc` interpreter handler is kept as a plain mul-add (or both sides are switched to `std::fma`
together) and the host FP flags are pinned on both. The real RVV difficulty is **completeness and
`vl`/SEW correctness**, not the FMA rounding question. Both interp and JIT *can* be made to agree on
vectors; it is engineering, not a fundamental obstacle. (The authoritative tier sidesteps all of this
anyway — see §4 — because FlowRV is an interpreter with no second JIT codegen to reconcile.)

## 3. Soft-vector alternative

Two deterministic ways to "have vectors" without trusting hardware RVV:

- **Scalar-lowered (available today, measured).** Compile workload C *without* `-march=...v` → plain
  scalar f64 loops. 5015 matrix: **interp 50 ms / JIT 13 ms, bit-perfect same-host and cross-host.**
  Zero new code, zero emulator risk. This is the recommended "soft-vector."
- **A true soft-RVV library** (emulate RVV semantics in scalar guest code): pointless for
  determinism — it is strictly more code than just writing scalar loops and gains nothing, since the
  deterministic result is identical and the "vector" is executed element-by-element anyway.

**Speed cost of scalar-lowered vs bit-perfect hardware RVV (corrected, well-loaded):** real, and in
favour of vectors — **~2.5× on a compute-bound f64 matmul, bit-identical**. The determinism-legal way
to express the reduction is a **pinned N-lane partition** (fixed accumulators, fixed-order combine),
not a strict-sequential loop. Measured on host AVX, `-ffp-contract=off -fno-fast-math`
(`evidence/vector-reduction-determinism.txt`):

| kernel | reduction form | scalar | autovec | speedup | bit-identical scalar≡vector? |
|---|---|--:|--:|--:|:--:|
| dot, N=2²⁰ (DRAM-bound) | strict-sequential | 481 ms | 498 ms | — (won't vectorize) | — |
| dot, N=2²⁰ (DRAM-bound) | **pinned 8-partition** | 446 ms | 334 ms | 1.45× | **yes** (`…729e`) |
| matmul 256² (compute-bound) | **pinned 8-partition** | 230 ms | 93 ms | **2.48×** | **yes** (`…0000`) |

Earlier draft wrongly concluded "vectors buy nothing on reductions" from an under-loaded N=48,
column-major (memory-bound) probe that failed to vectorize for *layout* reasons, not determinism ones.
The corrected picture: strict-sequential reductions don't vectorize (no reassociation allowed), but a
**pinned-grouping** reduction is bit-reproducible *and* vectorizes, so scalar-lowered gives up a real
~2.5×+ on compute-bound f64 kernels. The caveats: the partition width (**VLEN**) must be pinned across
replicas (different grouping = different bits), and on the *libriscv JIT* specifically the realized
gain is smaller than host AVX because the translator emits per-lane scalar C (not a true SIMD backend)
— but FlowRV, an interpreter, gains the *most* from vectors (dispatch amortization, §4). Net: there is
a genuine throughput case for bit-perfect vectors; it is gated by the emulator work, not by
determinism.

## 3b. Widening / mixed-precision — the narrow-data, wide-accumulate path (incl. TPU bf16)

The sharper framing of the vector question is **not** "native f64 vectors" but **widening**: multiply
narrow operands, accumulate into the next-wider type. The ladder is `int16×int16→int32/int64`,
`f16/bf16 × f16/bf16 → f32`, `f32 × f32 → f64` — i.e. RVV's `vwmacc` (integer) and `vfwmacc`
(float, incl. the bf16 `vfwmaccbf16` of the Zvfbfwma extension), finished by a **widening ordered
reduction** `vfwredosum` (narrow lanes in, wide accumulator out, left-to-right). This is exactly how
Google TPUs work — **bf16 multiply, f32 accumulate** — and it is the right target here for four
reasons:

- **Determinism, integer case: free.** `int16×int16→int32` (and `→int64` via `vwmacc`) is **exact** —
  no rounding at all, fully associative. Zero FP-determinism hazard. And the 5015 authoritative tick
  *already uses int16 velocity/acceleration with an int64 position accumulator* — it is the widening
  integer MAC shape, verbatim. This is the single best determinism/throughput fit in the whole study.
- **Determinism, float case: fits libriscv's model and improves precision.** Keeping the vector data
  at the **narrow** width (f32 — the only width libriscv's lane model implements) while accumulating
  in **f64** sidesteps the f64-vector gap entirely: the lanes stay f32, only the reduction accumulator
  widens. With `vfwredosum` (ordered) it is bit-perfect, *and* the f64 accumulator resists the
  cancellation that a pure-f32 reduction suffers. Same for `bf16/f16 data → f32 accumulate`.
- **Throughput: more lanes.** Narrow elements pack more lanes per the pinned VLEN (16 × 16-bit, or
  8 × f32, at 256-bit), so the per-lane widening multiplies parallelize and the reduction, expressed
  as a pinned-partition (§3), vectorizes too — compounding the ~2.5× §3 measured for same-width f64
  with the extra lanes narrow data buys.
- **Portability: bf16 is the ML-hardware lingua franca.** A bf16×bf16→f32 kernel maps onto TPUs and
  GPU tensor cores for the throwaway/prediction tier.

**The determinism caveat that cuts the other way:** "TPUs only do 16-bit floats" is a *throughput*
statement, not a determinism guarantee. TPU/XLA bf16 matmuls are **not bitwise-reproducible across
devices** — the systolic-array reduction order is implementation-defined and f32-accumulate rounding
varies by generation. So bf16-on-TPU belongs to the **throwaway/prediction tier** only. For the
**authoritative** bit-perfect tier the widening MAC must run with a **pinned reduction order**
(`vfwredosum`, or a software ordered accumulator on a deterministic engine like FlowRV) — which is
why the *integer* widening path (exact, order-independent) is the safe authoritative choice and the
float widening path is a client/prediction tool.

Status in libriscv: the widening ops are **named but unimplemented** (`VWMUL`/`VWMACC`/`VFWMUL`/
`VFWMACC`/`VFWREDOSUM` appear in the opcode-name tables but in none of the implemented `funct6`
cases — they hit the default trap). bf16/Zvfbfwma: absent. So this is target, not current capability.
Effort: the widening ops are an incremental add on top of §1's vtype/vl/SEW machinery (the integer
widening subset is the cheapest and highest-value, ~1 week in the FlowRV interpreter, determinism-free).

## 3c. SIMT (Slang / LeanSlang, GPU) — a different vector model, a different determinism surface

The LeanSlang-like matmul/reduction (workload C) is fundamentally a **SIMT** kernel, not an in-core
SIMD/RVV one, and the design **must support the SIMT model** because the source is **Slang**
(`slangc` → SPIR-V/Vulkan, Metal, CUDA, or CPU C++). SIMD and SIMT are different hardware models and
have different determinism surfaces:

| | SIMD (RVV, §1–3b) | SIMT (Slang/GPU) |
|---|---|---|
| Parallelism | lanes within one vector register, one thread | many threads (warps/subgroups), one scalar program each |
| Reduction hazard | cross-**lane** order (`vfredusum` vs `vfredosum`) | cross-**thread** order: subgroup/workgroup reductions, and especially **atomic-accumulate** into shared memory, are order-non-deterministic |
| FP portability | one emulator, pinnable | per-vendor **FMA/`mad` contraction**, transcendental differences; **not bitwise-reproducible across devices/vendors** |

So the *same* non-associativity problem reappears, now **across GPU threads**, plus a GPU-portability
problem on top. The determinism rules transfer and sharpen:

- **No atomic-accumulate reductions.** A `float` atomic-add into a shared accumulator is the SIMT
  equivalent of an unordered reduction — order is race-determined, so it is not bit-reproducible even
  on the same device run-to-run. Use a **fixed-order** reduction (deterministic tree with pinned
  grouping, or serial), not atomics.
- **Pin FMA/`mad` and ban fast-math intrinsics** in the Slang → backend compile, exactly as
  `-ffp-contract=off` scalar.
- **Backend choice *is* the tier.** Cross-vendor GPU SIMT cannot be made cross-replica bit-perfect, so
  it cannot carry the authoritative path. The deterministic SIMT route is **`slangc → CPU C++`**
  (scalar-lowered SIMT, ordered reduction, pinned FP — bit-perfect and portable, and it is just the
  scalar-lowered kernel of §3 by another front-end), or a **single pinned device** for a client that
  tolerates "same-hardware-only" reproducibility.

Tiering for the Slang/SIMT kernel:

- **Authoritative:** do not run SIMT on GPU for agreement. Either `slangc → CPU C++` (deterministic)
  or keep authoritative math in FlowRV/integer. GPUs are off the authoritative path by construction.
- **Bit-perfect client:** `slangc → CPU C++` with pinned FP + ordered reduction (bit-perfect), or a
  single pinned GPU device if "this-GPU-only" reproducibility is acceptable.
- **Throwaway / prediction:** full GPU SIMT — Vulkan/Metal/CUDA, and **TPU/`bf16` from Slang** here —
  maximum speed, determinism not required. ("TPUs only do 16-bit float from Slang" lands precisely in
  this tier: bf16×bf16→f32 is the throughput path, and TPU/XLA bf16 matmuls are not cross-device
  bit-reproducible anyway, so they are prediction-only, consistent with §3b.)

Net: SIMT is supported (Slang is the single source across all backends); bit-perfect SIMT = the CPU
C++ backend with the same ordered-reduction + FP pins, and GPU/TPU SIMT is the prediction accelerator.
The RVV discussion (§1–3b) is the orthogonal *in-core RISC-V guest* vector story (FlowRV integer
widening; libriscv client); Slang/SIMT is the *GPU-accelerator* story. They are different "vectors."

## 4. Integer RVV for the authoritative tier (FlowRV)

Integer vector ops are **exact and associative**, so they carry **no FP-determinism hazard at all** —
and under Sim2 everything FlowRV does is deterministic by construction regardless. So integer RVV is a
pure **throughput** question, decoupled from the float-RVV determinism problem.

The interesting twist: **in an interpreter, vectors win more than on native hardware.** An interpreter
spends most of its cycles in fetch-decode-dispatch; one integer vector instruction processing N
elements amortizes that dispatch over N, so the speedup on a wide integer kernel can approach the lane
count *in dispatch terms*, even though FlowRV has no host SIMD. For a Flow-actor interpreter stepping
one instruction at a time, that is a real and safe win.

**But**: (a) it requires implementing the integer RVV subset (vsetvli + integer VV/VX/VI ALU +
`vredsum` etc.) in the FlowRV interpreter — comparable to the interpreter work in §1 minus the FP/JIT
parts, **~1–2 weeks**; and (b) it only pays if authoritative workloads have **wide data-parallel
integer kernels**. The 5015 authoritative tick (workload A) is largely serial scalar integration, not
vector-shaped. Verdict: **defer until an authoritative workload is demonstrably vector-shaped**
(e.g. batched entity integration over many entities per tick); then integer RVV in FlowRV is
worthwhile and determinism-free, and it should be built before any float RVV.

## 5. Recommendation — when vectors become bit-perfect-usable, per tier

| Tier | Vectors now? | In-core RVV path (RISC-V guest) | SIMT/Slang path (LeanSlang kernel) | When it's worth it |
|---|---|---|---|---|
| **Authoritative** (FlowRV/Sim2) | **No — stay scalar** | **Integer widening RVV** (`vwmacc` int16→int32/64, exact/associative) in the FlowRV interpreter; no JIT to reconcile. ~1 wk | `slangc → CPU C++`, scalar-lowered, ordered, no atomics — or keep authoritative in FlowRV/integer. **GPU off this path.** | Only once a workload is wide-**integer**-shaped (batched entity updates). Determinism free; throughput call. **Integer widening before any float vectors.** |
| **Bit-perfect client** (MuJoCo) | **No — scalar-lowered f64** (measured bit-perfect, 5015) | **Pinned-partition** reductions + **widening f32→f64** (`vfwmacc`+`vfwredosum`, lanes narrow, accumulate wide, fixed grouping) rather than native f64 RVV; needs §1 emulator work + JIT parity, `-ffp-contract=off` both sides. ~4–6 wk + differential harness | `slangc → CPU C++` with ordered reduction + pinned FMA (bit-perfect), or a **single pinned GPU device** if same-HW-only reproducibility suffices | **Worth ~2.5×+** on compute-bound f64 kernels (§3), bit-identical — not "nothing". Gated by emulator effort + a pinned VLEN, not by determinism. Medium priority. |
| **Throwaway prediction** | Scalar now; vectors later | Any RVV once libriscv runs it (determinism not required: `vfredusum`/fast-math fine) | Full GPU SIMT — Vulkan/Metal/CUDA, and **TPU `bf16` from Slang** (bf16×bf16→f32); not cross-device reproducible, fine here | When speed matters; blocked today for RVV (libriscv can't run V), available now for GPU/Slang. |

**Unblock criteria (what must be true before we pick vectors up):**
1. libriscv executes a clang-autovectorized RVV program end-to-end (vsetvli honored, `vl`/SEW
   correct, f64 loads, conformant `vfredosum`) — i.e. §1's interpreter work lands; **and**
2. for the client tier, the libriscv **JIT** is proven bit-identical to the interpreter on a vector
   differential harness with `-ffp-contract=off` pinned on both builds (§2); **and**
3. reductions in the target kernels are expressed as **pinned-partition fixed-order** trees with a
   **pinned VLEN** (not strict-sequential, not `-ffast-math`), which §3 shows is bit-perfect *and*
   ~2.5×-faster — so a compute-bound f64 matmul *is* now a beneficiary, contrary to the earlier draft;
   and
4. for the SIMT/Slang kernel, the **CPU C++ backend** is the bit-perfect path (ordered reduction, no
   atomic-accumulate, pinned FMA); GPU/TPU SIMT is accepted as prediction-only, not cross-replica
   (§3c). The first vector code to write is **integer widening** (`vwmacc`), exact and determinism-free
   (§3b/§4), before any float RVV or GPU bit-perfect effort.

**Near-term call: vectors deferred, stay scalar — because the emulator can't run RVV yet, not because
determinism makes vectors pointless.** Corrected: deterministic vectors are worth ~2.5×+ (pinned
partition + pinned VLEN, bit-identical), so there is a real prize once the ~4–6 wk of libriscv/FlowRV
V work lands. Scalar-lowered f64 is the correct *interim* path (bit-perfect today, zero new code). The
first vector code to write is still **integer widening in FlowRV** (exact, determinism-free, matches
the int16 authoritative data), then **pinned-partition f64 (and f32→f64 widening)** for the client
tier. This file is the unblock checklist.

## Evidence
- `evidence/libriscv-rvv-gap.txt` — source audit of libriscv's RVV (line-referenced).
- `evidence/vector-reduction-determinism.txt` — **corrected** well-loaded probes: strict-sequential
  won't vectorize, but a pinned-partition reduction is bit-identical scalar≡vector and **2.48× on a
  compute-bound f64 matmul (230 → 93 ms)**. (Supersedes the earlier under-loaded ceiling probe.)
- Scalar-lowered bit-perfect numbers: `../5015-riscv-featureset/evidence/matrix.txt`
  (`C/rv64gc[ordered,contract=off]`).
