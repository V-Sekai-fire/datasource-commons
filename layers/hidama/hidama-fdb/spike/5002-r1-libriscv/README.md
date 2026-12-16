# RFD66606-5002 — R1: libriscv suspend/resume under the JIT

Proves the **load-bearing assumption** of `docs/design/stored-procs-under-flow-engine.md`
(risk **R1**, and the determinism controls of **U3**) in isolation, before the stored-proc
layer is built on top of it.

> **R1.** The whole execution model rests on `vm->run()` returning at an `ECALL` and
> re-entering at the saved PC, with registers, PC and the instruction counter preserved
> across the native-stack unwind, **for the binary translator (JIT) and not only the
> interpreter.**

## What the guest + host do

`guest.c` is a freestanding RV64 **fixed-point** (integer-only, no float, no libc) program.
It injects a seed via a host-call, then loops 1000 times running a pure-integer xorshift
PRNG and, each iteration, calls the host over the stored-proc host-call ABI
(op# in `a7`, args in `a0..a6`, status back in `a0`, value in `a1`):

- `OP_GET_SEED` (sync) — host writes the seed into `a0` inline, no suspension.
- `OP_GET` (async) — the handler records the request and calls `machine.stop()`; the host
  loop performs the one "storage" read and writes the result back into `a0`/`a1`, then
  `resume()`s. **This is the suspend/resume path R1 is about.**
- `OP_LOG` (sync) — a compute checkpoint.
- `OP_COMMIT` (async) — a durable event; its own "short transaction", versionstamped.
- `OP_EXIT` (async) — final result in `a0`; host stops the machine.

Every value the guest accumulates depends on a host write-back, so the final result is only
reachable if each suspension genuinely preserved and resumed guest state.

`host.cpp` runs the guest under the **interpreter** and under the **JIT**, and checks:

| Check | Design claim it validates |
|---|---|
| binary translation was actually active | R1 is tested under JIT, not interpreter |
| guest suspended at ≥1 ECALL and ran to completion | re-entrant VM suspend/resume at ECALL |
| PC + instruction counter unchanged across each write-back (asserted in `service_async`) | "registers, PC, instruction counter preserved across the native-stack unwind" |
| **interpreter == JIT**: identical host-call stream + final state | the within-sim differential oracle (U3), interpreter ≡ translator |
| JIT run reproducible across runs | fixed-point guest replay determinism (U3) |
| tiny instruction-budget slicing reproduces the unsliced result | instruction budget is a sliceable, deterministic suspension proxy (metering / fairness) |
| a different injected seed ⇒ a different host-call stream | the harness genuinely depends on guest↔host I/O |

## Backend / configuration

The JIT backend is libriscv's **emit-C → external compiler (`$CC`, clang here) → `.so` →
`dlopen`** path (`RISCV_LIBTCC=OFF`). This is the backend the design prefers — "emitted C +
pinned clang flags are auditable and reproducible" — and, because it loads executable code
from a compiled file rather than `mprotect`-ing heap pages, it is **not** blocked by SELinux
W^X (libriscv's in-process libtcc JIT *is*: it fails with `tcc: error: mprotect failed` on
Fedora/SELinux, and silently falls back to the interpreter — which is why libtcc is disabled
here).

## Run

```
# needs: clang (cross-compiles RV64 + is the translator's $CC), ld.lld, cmake, ninja
LIBRISCV_DIR=/path/to/libriscv CC=clang ./build.sh
```

`LIBRISCV_DIR` defaults to `$HOME/fire/6-datasource/libriscv`. Set `VERBOSE=1` to see the
translator emit and activate the `.so`; `KEEPCODE=1` keeps the emitted C.

## Result

`SPIKE PASSED (0 failures)` on 2026-11-29 (libriscv rev `0d897923`, clang 22.1.8, Fedora 44,
SELinux enforcing). Full captured output in `evidence/expected-run.txt`.

```
guest run: result=32423530  host-calls=1623  suspends(ECALL)=1496  commits=496  retired-instr=21813
first suspend: pc=0x1119e ic=15   last-suspend ic=21798
  [PASS] binary translation (JIT) was actually active
  [PASS] guest suspended at >=1 ECALL and resumed to completion
  [PASS] interpreter == JIT: identical host-call stream + final state
  [PASS] JIT run is reproducible (same seed -> same trace+result)
  [PASS] tiny instruction-budget slicing reproduces the unsliced result
  [PASS] a different injected seed yields a different host-call stream
  [PASS] durable-event commit channel exercised
```

The JIT really engaged: the translator compiled the hot loop to a shared object with
`clang -O2 -shared ... -o /tmp/rvbintr-… /tmp/rvtrcode-…` (the emitted C and the `.so` are
in `evidence/`), and `is_binary_translation_enabled()` returned true. The guest then
suspended and resumed **1496 times through translated code**, finishing with the same result
the interpreter produced.

The contract is visible in the emitted C itself (`evidence/translated.c`): every ECALL in
translated code goes through

```c
static inline int do_syscall(CPU* cpu, uint64_t counter, uint64_t max_counter, addr_t sysno)
{
    INS_COUNTER(cpu) = counter; // instruction counter written back into the heap Machine
    MAX_COUNTER(cpu) = max_counter;
    addr_t old_pc = cpu->pc;
    api.syscalls[SPECSAFE(sysno)](cpu);          // our handler -> machine.stop()
    // Resume if the system call did not modify PC, or hit a limit
    return (cpu->pc != old_pc || counter >= MAX_COUNTER(cpu));
}
```

i.e. the translated code reifies the instruction counter and PC into the heap `Machine`
before the host-call and returns to the host loop when `stop()` fires, so re-entry resumes at
the saved PC with the counter preserved — exactly R1, for the translator and not only the
interpreter.

### Scope — what this does and does not prove

- **Does** prove R1's mechanism (basic-block-boundary suspend/resume with registers, PC and
  instruction counter preserved, under the clang-`.so` JIT) and the parts of U3 testable in
  isolation: interpreter≡JIT equivalence, fixed-point reproducibility, deterministic
  instruction-count metering/slicing.
- **Does not** cover (these belong to the later engine + sim-workload steps): suspend/resume
  driven by a real Flow `ACTOR`'s `wait()` — this host loop stands in for the outer executor
  actor; in-sim BUGGIFY determinism of a guest under `fdbserver -r simulation` (U3's remaining
  item); float-trap / `-ffp-contract` controls (the guest is integer-only by construction
  here); and AOT content-addressed `.so` caching with a pinned clang.
