<!--
SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>
SPDX-License-Identifier: MIT
-->
# RFD66606-5023 — AOT-compile the RelEngine evaluator together with the rules (the Futamura first projection)

Spike for Plan E (the relational-logic engine; the fork `V-Sekai-fire/datasource-foundationdb`
`fdbserver/workloads/RelEngine.{h,cpp}` + [`domain/spec/Hidama/RelEngine.lean`](../../domain/spec/Hidama/RelEngine.lean)).

**Hypothesis.** The generic rules-as-data evaluator, specialized against a *fixed* rule set at
build time and fused under LTO, gives the identical results as interpreting the rules at runtime —
but without the rule-table scan, the byte deserialization and the generic dispatch. This is the
Futamura first projection: `mix(interpreter, program) = compiled program`; here the "program" is
the stored rules, so the specialized engine *is* the compiled rule set.

## The mechanism chosen (and why)

A **standalone native host harness**, not `fdbserver`. The engine (`engine.h`) is ported faithfully
from the fork's recursive, multi-valued `RelEngine.cpp` (`spike/5021-query-surface`): top-down /
SLD, depth- and fuel-bounded, union of rules and facts, the `ext_of` builtin, the exact byte rule
serialization and the exact FDB string-tuple key encoding. The only shims are `std::string` for
`Value`/`Key` and an **ordered** `std::map` in place of an FDB `Transaction` — key-ordered reads,
vector/ordered-map iteration, no hashing — so the harness keeps the determinism property the
authoritative path needs. This avoids contending with the concurrent `fdbserver`/nix build on the
box: a lightweight `clang -O2 -flto` build of a few translation units.

**Specialization is real partial evaluation, not a table swap.** `specialize.py` (the `mix`) reads
each rule set as data and *unrolls* the generic `evaluateGoal`/`continueBody` loops against it:

- the rule-table range scan over `("rule", pred, *)` → **gone** (the rules are the code);
- the `Rule` byte-deserialization (`ByteReader`, per query) → **gone**;
- the per-term `kind` branch and the generic `Bindings` vector → **gone** (variables become local
  `std::optional<Value>` slots `b0, b1, …`; unification is concrete per-position compares/assigns);
- the generic predicate-string dispatch for sub-goals → **gone** (a sub-goal to an IDB predicate is
  a direct call to that predicate's specialized function; to an EDB-only predicate, an inline read).

What stays is exactly the one primitive that **cannot** be specialized away — binary-EDB fact
resolution (`aot_edb`: point / forward-range / reverse-range) — because facts are data read from
the store at runtime, and the inherent recursion of a recursive rule set. The generated code is
committed (`generated_aot.h`) and reproducible from `specialize.py`.

Two independent transcriptions of each rule set are a bonus differential check: the interpreter
reads the rules **serialized to bytes** from the C++ `Rule` AST (`corpus.h`), while the AOT path is
compiled from the Python AST (`specialize.py`); agreement means both encodings are faithful.

## The corpus + oracle

The golden results are transcribed from the Lean model's `#guard` examples
([`RelEngine.lean`](../../domain/spec/Hidama/RelEngine.lean), the semantic oracle): `content_type`
via `ext_of`+`mime` (`/index.html`→`text/html`, `/site/main.css`→`text/css`, `/archive.zip`→∅,
absent-not-null); the Lean `rebacDb` `can_view` ALLOW/DENY; the fork `rebac_check_guest.c` recursive
`member`/`can_read` over a **cyclic** subgroup graph (`admins→staff→everyone→admins`); and the
`reach` transitive closure over a `a→b→c→a` cycle.

## Results

### Differential correctness — PASS

All 11 corpus queries give **AOT == interpreted == Lean oracle** (`build/check`). The AOT path's
`ruleScans` and `ruleDeserializations` meters are **0** on every query (asserted), while its
`factReads` match the interpreter's — the specialization removed the rule-interpretation work and
nothing else. The interpreter's per-query structural work shows what was removed, e.g. the cyclic
`member(alice)` closure costs the interpreter **559 rule-table scans + 32 rule-deserializations**;
the AOT path does **0 + 0**.

### Determinism — PASS

Each query is bit-identical on a double run (ordered, not merely set-equal), for both engines. The
checker built at **-O0, -O1, -O2 and -O2 -flto produces byte-identical output** (`evidence/out_*.txt`
diff clean) — optimization level and LTO do not change results. Integer/key-ordered throughout (an
ordered `std::map`, vector iteration, an order-preserving `nub`), so it stays compatible with the
eventual BUGGIFY/Sim2 path.

### Speed — AOT+LTO vs interpreted rules-as-data

AOT+LTO vs interpreted rules-as-data, 60000 iterations per query (`evidence/bench.txt`):

| query | interp ms | aot ms | speedup |
|-------|----------:|-------:|--------:|
| ctype /index.html | 235.0 | 69.0 | 3.41x |
| ctype /site/main.css | 171.7 | 66.6 | 2.58x |
| ctype /archive.zip (∅) | 129.5 | 44.3 | 2.92x |
| mime fact lookup | 37.5 | 26.7 | 1.40x |
| REBAC view alice ALLOW | 846.3 | 339.6 | 2.49x |
| REBAC view bob DENY | 562.0 | 164.5 | 3.42x |
| REBAC guest member(alice) closure | 43227.5 | 25935.3 | 1.67x |
| REBAC guest can_read(alice) | 50580.8 | 18125.0 | 2.79x |
| REBAC guest can_read(carol) DENY | 2588.0 | 464.5 | 5.57x |
| reach(a) = {b,c,a} | 18374.7 | 3963.9 | 4.64x |
| reach(a,c) | 9800.8 | 3323.4 | 2.95x |
| **TOTAL** | **126553.8** | **52522.9** | **2.41x** |

Honest reading: the largest win is where the interpreter's fixed per-query scan+decode dominates
and derives little (carol DENY **5.57x** — re-scan + re-deserialize the rules only to find nothing;
the AOT path has no scan). The smallest is a pure fact lookup (**1.40x** — almost no rule work to
remove). The deep cyclic closures (`member`/`can_read`, **1.67–2.79x**) are capped because both
engines walk the same graph and do the identical fact reads — specialization removes the
interpretation overhead, not the traversal. These are allocation-bound microbenchmarks (every key is
a freshly built string); `perf` instruction counts were unavailable (broken under this WSL2 kernel),
so the deterministic engine-step meter stands in — e.g. the interpreter spends 559 rule-scans + 32
deserializations on the `member(alice)` closure that the AOT path removes entirely (0 + 0).

### How much the rules actually specialized under LTO

The partial evaluation happens at **source** level (`specialize.py`), so most of the win is already
there at `-O2`; `-flto` then fuses the separate specialized TU into the caller so the `aot_edb`
reads and the recursion inline across the object boundary. The honest split: the big multiplier is
removing the scan/decode/dispatch (partial evaluation); LTO adds a smaller cross-TU-inlining margin
on top (two-TU `-O2` vs two-TU `-O2 -flto`), and the single-TU `-O2` build is the inlining ceiling.
On the content-type join the interpreter's fixed overhead (one range scan + one decode per query)
dominates, so the AOT speedup is largest there; on the deep cyclic closures the shared recursion and
the identical fact reads cap the speedup, because both engines must still walk the same graph.

## Determinism if this moves onto the authoritative path

The harness is a native program; to run inside `fdbserver` under Sim2/BUGGIFY the specialized
functions must (a) read through the `Transaction` with the same key-ordered `getRange`/`get` the
generic engine uses (no `std::map` shim, no hashing), (b) `co_await` those reads — the generator
would emit the coroutine form of the same unrolled body — and (c) keep the global fuel/depth bounds
so a recursive rule set terminates identically on cyclic data. Because the specialization is a pure
source transform over the *same* reads in the *same* order, the Sim2 read schedule is unchanged, so
two same-seed runs stay bit-identical — the specialized engine is observationally the generic engine
with the rule-interpretation cost removed.

## Apparatus (re-runnable)

| File | Role |
|------|------|
| `engine.h` | the generic rules-as-data evaluator + the ordered-store/FDB shims (ported from the fork) |
| `specialize.py` | the partial evaluator (`mix`): emits `generated_aot.h` + `corpus.h` from the rule sets |
| `generated_aot.h` | GENERATED — the rules specialized into the engine (the Futamura output) |
| `corpus.h` | GENERATED — facts + the same rules serialized for the interpreter + the golden oracle |
| `check.cpp` | differential correctness + determinism (exit != 0 on any mismatch) |
| `bench.cpp` | wall-clock AOT+LTO vs interpreted, with the deterministic engine-step count |
| `build.sh` / `run.sh` | `clang -O2 -flto` build + the full evidence run (nice'd) |
| `evidence/` | captured check, opt-level determinism and benchmark output |

Run: `./run.sh [iterations]`.
