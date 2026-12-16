# hidama spike backlog

The spikes still needed, each the follow-up proof a landed spike named. A serial is allocated from
`docs/rfd/SERIALS.md` when the spike starts, not here; the numbers below are proposed. Every runnable spike
carries a planted control the gate must catch. Newest work last; done entries move to `LOGBOOK.md`.

---

## 5043 — resident `on tick:` φ resume proof

Closes the main open item of spike 5041. A real `rv64imac` `logic` guest, built from a `.vsrel` `on tick:`
program and driven through the FlowRV `NETPHYS_TICK` harness, computes `phi = frac(committed_tick /
period_ticks + p)` in fixed-point and commits `f(phi)`. A fresh interpreter re-steps the committed state and
must commit the identical value. This also exercises the committed-tick clock source: the host hands the guest
the FDB tick, not the process-local `native_tick`, and the state round-trips through op 32 under CORE.md's
stateless re-step.

- Reuses: spikes 5010 and 5011 (FlowRV), 5008 or 5025 (resume and lease).
- Planted control: a guest that seeds φ from VM-local state, or from the process-local `native_tick`, must
  diverge after re-step (`NO_RESUME`).
- Depends on 5044 (the resident tick op in the ABI) and 5047 (the committed tick-number relation).
- Load-bearing: this is the only remaining correctness risk, so it comes first.

## 5044 — the resident tick op in the ABI

Closes the second open item of spike 5041. A decision, likely a `decided:` document rather than a runnable,
placing the resident tick hypercall (`NETPHYS_TICK = 1000` on FlowRV) into PROTOCOL.md's closed op table, or
recording it as a separate resident-coupling hypercall, without breaking the closed-ABI and closed-kinds
discipline.

## 5045 — casync inline-versus-separate byte equivalence

Closes the confirmatory check of spike 5042. Chunk `guest ++ geometry` for several builds that share one
guest, and chunk the guest alone; the unique chunk sets must be equal, confirming that packaging, inline or as
its own artifact, does not change transfer bytes.

- Apparatus: `contrib/fz/src/casync/casync_index.h` and the fork's `casync_programs_differential.cpp`, the path
  spike 5037 already uses.
- Planted control: a guest that differs per build must not deduplicate.
- Cheap, because it reuses spike 5037's tooling.

## 5046 — phase-decode fidelity bake

Closes the open fidelity item of spike 5040. Fit the decoder, choosing `L` and training or freezing the
`deconvs` weights, against a real motion clip, and measure pose error against the floating-point reference.
Confirm the fixed FSQ grid preserves WalkTheDog's cross-body alignment.

- Needs a WalkTheDog checkpoint and motion data, which spike 5040 did not reuse.
- Planted control: an untrained or random-weight decoder must miss the target by a wide margin.
- This is a training and bake task more than a determinism spike, so it waits on a checkpoint.
- Spawns a follow-up only if the bake shows the fixed FSQ grid loses WalkTheDog's cross-body alignment: a
  calibrated or frozen-learned quantization to recover it. It is not a committed spike unless that result
  appears.

## 5047 — the committed tick-number relation

Closes the first open reconciliation of spike 5041, and is the clock source spike 5043 reads. The host writes
the monotone step count to FDB in the same transaction as each tick-commit, keyed so a re-stepped or migrated
guest reads the identical number, and the `on tick:` `t` is sourced from it rather than from the process-local
`native_tick`. This reconciles the logic language's resident keep-area model with CORE.md's stateless re-step:
the clock, like all state, lives in FDB.

- Planted control: a counter kept only in VM-local state, reset by a fresh interpreter, must give a different
  number after re-step.
- Small: the value is an integer committed in the tick-commit transaction that already exists.

---

## Settled, no spike needed

- Decode determinism and the `f`, `p`, and `A` split across `loop` and `keyframes`: proven by spike 5040.
- The step-count phase clock and the `on tick:` reuse (spike 5041), and the inline content-addressed guest
  (spike 5042): decided; only the proofs above remain.

## Fixed point

Expanding each spike's own follow-ups reaches a fixed point: 5043 depends on 5044 and 5047; 5044 is a decision
over an op the FlowRV interpreter already implements; 5045 and 5047 are self-contained; 5046 spawns only a
conditional alignment follow-up. 5047 is the one spike this expansion added, and it spawns nothing further. A
further pass adds no spike, so this backlog is closed, and a new entry appears only when a spike's result opens
something the design did not foresee.
