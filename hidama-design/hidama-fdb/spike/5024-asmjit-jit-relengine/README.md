<!--
SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>
SPDX-License-Identifier: MIT
-->
# RFD66606-5024 — JIT-compile the specialized RelEngine with asmjit (deterministic binary translation)

The sibling of [spike 5023](../5023-aot-relengine/README.md). 5023 did the Futamura first projection by
emitting **C++ source** and building it with `clang -O2 -flto`. This spike does the *same*
specialization as a **runtime host machine-code emitter** with **asmjit** — the "deterministic binary
translation (JIT)" direction — and answers the question that an AOT build sidesteps: **can a JIT sit
on the authoritative, BUGGIFY-deterministic path?**

Plan E context: the fork `V-Sekai-fire/datasource-foundationdb` `fdbserver/workloads/RelEngine.{h,cpp}`
+ [`domain/spec/Hidama/RelEngine.lean`](../../domain/spec/Hidama/RelEngine.lean) (the semantic oracle).

## Reused from 5023 (unchanged)

`engine.h` (the generic recursive, multi-valued, depth/fuel-bounded rules-as-data interpreter + the
ordered FDB-tuple key-store shim) and `corpus.h` (the 11-query corpus + golden tuples transcribed from
`RelEngine.lean`'s `#guard`s) are copied verbatim from 5023. The interpreter and the golden oracle are
the differential baseline; the only new thing is a **different codegen backend**.

## The mechanism — asmjit, emitting native x86-64

`jit_rules.h` carries the four fixed rule sets as data (transcribed 1:1 from 5023's `specialize.py`
`RULESETS`). `jit_emit.cpp` is the partial evaluator: for each IDB predicate it emits one native
function whose body is the generic `evaluateGoal`/`continueBody` **unrolled** against that predicate's
rules. In the emitted machine code:

- the rule-table range scan over `("rule", pred, *)`, the `Rule` byte-deserialization and the generic
  per-term `kind` dispatch are **gone** — the rules *are* the instructions;
- rule **variables are int64 stack slots** (`-1` = unbound), so **unification is a concrete integer
  compare** (`cmp` + a conditional branch), not a generic `Bindings`/`std::optional<string>` step;
- a sub-goal to an **IDB** predicate is a **direct relative `call`** to that predicate's emitted
  function (recursion — `member`, `reach`, `can_view` — is the function calling itself); a sub-goal to
  a **stored relation** is a call to the kept binary-fact primitive;
- values are interned to **dense int64 ids**, so the whole evaluator runs on integers; results are
  mapped back to strings only for the differential check.

What stays in `jitrt.h` as ordinary resident C functions (reached through a fixed table — see below) is
exactly what **cannot** be specialized away: **binary-fact resolution** `rt_edb` (point / forward-range
/ reverse-range over the *same* ordered store, the *same* FDB tuple keys, the *same* `factReads`
accounting as the interpreter — facts stay data read at runtime), the `ext_of` builtin (`extensionOf`,
reused from `engine.h`), and the solution-frame bookkeeping. The emitted ABI of a predicate is
`void pred(JitCtx* ctx, i64 resultFrame, i64 a, i64 b, i32* fuel, i32 depth)`.

asmjit is fetched + built static by `build.sh` (pinned rev `c5e044a`); the whole build is a lightweight
`clang` + asmjit link — **no fork worktree is touched and `fdbserver` is not built**.

## The gates

### 1. Differential correctness — PASS

All 11 corpus queries give **JIT == interpreted == Lean oracle** (`build/check`, `evidence/check.txt`):
`content_type` (incl. `/archive.zip` → ∅, absent-not-null), `can_view` ALLOW/DENY, the recursive
`member`/`can_read` over the cyclic `admins→staff→everyone→admins` graph, and `reach` over the
`a→b→c→a` cycle. The JIT's **fact reads equal the interpreter's on every query** (e.g. the cyclic
`member(alice)` closure: **561 == 561**; `reach(a)`: **97 == 97**), and the JIT's `ruleScans` /
`ruleDeserializations` are **0** — the specialization removed the rule-interpretation work and nothing
else. Two independent transcriptions cross-check: the interpreter reads the rules serialized to bytes
(`corpus.h`), the JIT is emitted from `jit_rules.h`.

### 2. Determinism — the JIT question — PASS

**(a) Codegen is fork-free / reproducible.** The emitted machine code is **4390 bytes with
FNV-1a `0x626299f199027b51`**, **byte-identical** across two independent `jitBuild()`s in one process
*and* across two separate processes (`evidence/codegen_determinism.txt`). It has **0 relocations** and
is **position-independent** — every runtime call goes through a fixed pointer table at the head of
`JitCtx` (`call [ctx + 8*idx]`), and intra-buffer recursion is a relative `call`, so **no absolute or
ASLR-dependent address is ever baked into the code**. Therefore the bytes we hash are exactly the bytes
that execute, at any load address. Codegen is a pure function of the rule set.

**(b) Results are double-run bit-identical.** Each query is bit-identical (ordered, not merely
set-equal) on a double run. Integer / key-ordered throughout: value ids are dense integers assigned by
insertion order, the store is an ordered `std::map`, solution frames are ordered vectors, the de-dup is
an order-preserving `nub`, and the intern map is never iterated — **no floating point, no hash-order
dependence**, so it stays Unseed/BUGGIFY-compatible.

**Verdict — can a runtime JIT sit on the authoritative path? Yes, as emit-once-then-run with codegen
outside the simulated timeline.** The two ways a JIT could break BUGGIFY determinism are both closed
here: (1) *non-deterministic codegen* is ruled out — the machine code is byte-identical across runs and
processes, so every replica emits the same function; (2) *codegen interleaving with the simulated
schedule* (allocating executable memory, running the emitter as part of a `co_await`'d transaction) is
avoided by emitting **once at rule-set/schema load**, off the hot path, and then calling the resident
function pointer from the deterministic evaluation — the run itself does no allocation of code and no
non-deterministic work. Under that discipline the JIT has the **same determinism guarantees as 5023's
AOT**, with the extra, proven property that the runtime emission is itself reproducible. (Moving it into
`fdbserver` adds the same `Transaction`/`co_await` reshaping 5023 notes; the emitted body would read
through the real key-ordered `getRange`/`get`.)

### 3. Benchmark — interpreter vs 5023 clang-LTO AOT vs asmjit JIT

`build/bench`, 60000 iterations/query, store built once per query (`evidence/bench.txt`). JIT **codegen
(emit) cost is reported separately** because a JIT pays it at run time:

> **JIT codegen (asmjit emit, all four rule sets): 0.282 ms for 4390 bytes — paid once, excluded from
> the run-time below.** (Amortized over any non-trivial query volume it is negligible.)

| query | interp ms | aot5023 ms | **jit ms** | jit/interp | jit/aot |
|-------|----------:|-----------:|-----------:|-----------:|--------:|
| ctype /index.html | 456.6 | 97.1 | 45.2 | 10.11x | 2.15x |
| ctype /site/main.css | 161.3 | 55.3 | 29.7 | 5.44x | 1.86x |
| ctype /archive.zip (∅) | 89.7 | 28.3 | 26.2 | 3.42x | 1.08x |
| mime fact lookup | 25.4 | 26.1 | 15.6 | 1.62x | 1.67x |
| REBAC view alice ALLOW | 583.3 | 178.8 | 122.7 | 4.76x | 1.46x |
| REBAC view bob DENY | 496.4 | 155.5 | 100.1 | 4.96x | 1.55x |
| REBAC guest member(alice) closure | 41890.6 | 17597.7 | 11876.6 | 3.53x | 1.48x |
| REBAC guest can_read(alice) | 40349.0 | 19206.4 | 12139.8 | 3.32x | 1.58x |
| REBAC guest can_read(carol) DENY | 2100.7 | 434.5 | 353.6 | 5.94x | 1.23x |
| reach(a) = {b,c,a} | 14916.8 | 3888.8 | 1713.5 | 8.71x | 2.27x |
| reach(a,c) | 9575.2 | 2585.3 | 1515.6 | 6.32x | 1.71x |
| **TOTAL** | **110645.0** | **44253.7** | **27938.4** | **3.96x** | **1.58x** |

**Honest reading.** The **3.96x over the interpreter** is the Futamura win (removing the scan / decode /
dispatch), the same lever as 5023. The **1.58x over 5023's clang-LTO AOT** is **not** asmjit
out-optimizing clang — it is almost entirely the **int-id value model**: this JIT runs unification and
bindings on interned `int64` ids, while the interpreter and 5023's AOT carry `std::string` values and
`std::optional<std::string>` bindings. The algorithm is provably identical (fact reads match to the
count); the value representation differs. A clang AOT over the same int-id model would close most of
that gap. The emit cost (0.282 ms) is three to five orders of magnitude below any of the per-query
run-times, so for a resident rule set the JIT and AOT are run-time equivalent up to the value model.

### 3b. Three-way on-CPU profile (bpftrace)

`perf` is broken on this WSL2 kernel, but bpftrace `profile:hz:999` resolves stacks from BTF. Sampling
each engine for 15 s (frame pointers on; `evidence/profile.txt`, `evidence/ip_*.txt`,
`evidence/maps_*.txt`; post-processed by `profsum.py` which classifies each sampled IP by module and
symbolizes the binary frames with `addr2line`):

| module | interp | aot5023 | jit |
|--------|-------:|--------:|----:|
| bench binary (key-encode + `rt_edb` + containers) | 50.2% | 47.4% | 48.8% |
| libc (malloc/free) | 44.6% | 48.3% | 42.8% |
| libstdc++ | 5.2% | 4.4% | 5.0% |
| **JIT emitted code** | 0% | 0% | **3.4%** |

All three are **allocation / string-key bound** — every store key is a freshly built `std::string`, so
libc `malloc`/`free` is ~43–50% everywhere (these are microbenchmarks of the shim, not of `fdbserver`).
The telling split is in the symbolized `bench` frames: the interpreter's hot frames are
`std::_Rb_tree::_M_lower_bound` (the rule-table + fact scans) and `std::string`/`std::optional<string>`
churn; the JIT has **no rule-scan frames at all** — its hot frames are `rel::encodeElement` /
`rel::decodeTrailingElement` (the **kept** `rt_edb` primitive building/decoding store keys) plus
`construct_at<std::pair<long,long>>` (the cheap int-id solution tuples, versus the AOT's
`std::string` copy/dispose). Only **3.4% of cycles are in the emitted machine code itself** — the
recursion and unification are cheap; the cost that remains is the fact resolution both paths must do.
This is the honest ceiling: a JIT (or AOT) removes the interpretation overhead, not the store I/O.

## Generalization (design only, not built here)

The same asmjit mechanism is the natural backend for the FlowRV **guest → native binary translation**
(RISC-V → x86-64 host) — the broader "deterministic binary translation" goal: emit a resident native
function from a guest ELF basic-block instead of from a rule set, with the identical determinism
discipline proven here (byte-identical, position-independent codegen through a fixed primitive table, so
every replica emits the same code; emit-once at load, off the simulated timeline). The guest's ECALLs
become the fixed-table calls that `rt_edb` is here. **This spike stays scoped to the RelEngine
evaluator;** the FlowRV translator is a separate serial.

## Apparatus (re-runnable)

| File | Role |
|------|------|
| `engine.h` | the generic rules-as-data interpreter + the ordered-store/FDB shims (reused from 5023) |
| `corpus.h` | facts + the same rules serialized for the interpreter + the golden oracle (reused from 5023) |
| `jit_rules.h` | the four fixed rule sets as data — the partial evaluator's input |
| `jitrt.h` | the runtime: `JitCtx`, the fixed primitive table, and the kept primitives (`rt_edb` et al.) |
| `jit_emit.{h,cpp}` | the asmjit partial evaluator — emits native x86-64 per IDB predicate; hashes the code |
| `check.cpp` | differential correctness + determinism + codegen reproducibility (exit != 0 on any miss) |
| `bench.cpp` | three-way wall-clock (interp / 5023 AOT / JIT), emit cost split out, single-engine `--pid` mode |
| `aot5023.h` / `aot5023_impl.cpp` | 5023's committed clang-LTO AOT output, the benchmark baseline |
| `profsum.py` | classifies + symbolizes the bpftrace samples into the profile table |
| `build.sh` / `run.sh` | fetch+build asmjit, build, run all checks + the benchmark + the bpftrace profile |
| `evidence/` | captured check, codegen-determinism, benchmark, profile, and the emitted asm listing |

Run: `./run.sh [iterations] [profile_iterations]`.
