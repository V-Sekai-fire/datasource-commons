# RFD66606-5010 — a RISC-V (RV64I) interpreter as a Flow ACTOR

The big one: write the guest VM *in Flow* instead of vendoring libriscv into hidama's authoritative
path. Two hard problems dissolve.

- **R1 (suspend/resume at ECALL) becomes trivial.** The guest's ECALL is literally `wait(delay(0))`
  in the interpreter's actor loop; the guest's registers and pc are the actor's own state. There is
  no native-stack unwind to preserve, no `machine.stop()`/resume contract — just a Flow await.
- **Determinism is free.** The interpreter is ordinary Flow code, so Sim2 orders every instruction
  step, every ECALL-wait and every yield-slice. Seed-reproducible by construction — none of the
  pinned-toolchain / `-ffp-contract` discipline that 5009 needed for the JIT.

So hidama's **authoritative** zone VM can be this Flow interpreter (deterministic, simulatable,
verifiable — the design already wanted a Lean RISC-V semantics as a differential oracle). The
libriscv **JIT** is then reserved for the **client/dirty** tier (speed), off the deterministic path.

## Apparatus

`FlowRV.actor.cpp` is a `TestWorkload` that embeds a register-only RV64I guest (`guest.c`, built
`clang --target=riscv64 -march=rv64i`; its flat `.text` is the byte array in the workload), loads it
at its entry, and runs fetch-decode-execute as an actor. The guest pulls a seed via ECALL, runs a
pure-integer xorshift loop, and reports the accumulator via ECALL. `check()` asserts the result
equals an **independent C++ reference** of the same loop (correctness, not just determinism).

```
FDBSERVER=.../build/bin/fdbserver   # fdbserver with FlowRV compiled in
$FDBSERVER -r simulation -f FlowRV.toml -s <seed> -b on
```

## Result (2026-11-29) — PASS

```
seed 12345  Report="11139" Expect="11139"  unseed=32023  asserts=0   (both runs)
seed 99999  Report="11139" Expect="11139"  unseed=85856  asserts=0   (both runs)
```

- **Correct:** interpreter result == C++ reference (`11139`).
- **R1 dissolved:** every ECALL is serviced across a Flow `wait()`; guest state is actor state.
- **Deterministic:** same sim-seed → same Unseed; different seed → different interleaving.
- **Step-metered:** the `yield()` slice runs clean under the sim.

## Scope

RV64I base-integer subset, register-only guest with the `.text` embedded (no ELF loader, no memory
arena for loads/stores exercised, no M/A/F/D). Full RV64 + ELF loading + a memory arena, and
performance (an interpreter is slow — heavy guests stay on the JIT, client-side) are follow-on. The
load-bearing question — *can the VM be Flow, dissolving R1 and giving determinism for free?* — is
answered **yes**.
