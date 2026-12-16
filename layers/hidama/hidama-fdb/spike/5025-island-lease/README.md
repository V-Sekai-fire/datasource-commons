<!--
SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>
SPDX-License-Identifier: MIT
-->
# RFD66606-5025 — FDB island-lease: handoff latency, merge determinism, deterministic failover

Throwaway de-risk spike for the approved island-distribution plan
(`fuzzy-dazzling-penguin-of-906b3fc6`, **Stages 2–3**) — run *before* building the production
netphysd refactor. It does **not** touch weftspun (4700/8200/8210); it stands up its own single-node
scratch `fdbserver` (fork 7.3.82, the same binary weftspun runs) on **port 4850**, reuses the
fork's `libfdb_c` through the a2-venv `fdb` bindings (api 730), and re-implements the guest's
contact-island partition minimally (union-find over AABB overlap). The production source is the
same rule: the guest's own deterministic union-find over AABB overlap (`sleepIslandPass` in
`fdbserver/workloads/guests/mjc_world_guest.c` of the fork), with union over ascending body index and
the minimum body index as the representative, published in `CubePose.flags >> 8`. It is not MuJoCo's
native constraint islands (`mjENBL_ISLAND`).

## The one primitive under test
`("island_lease", island_id) -> (owner, expiry_ms)` in FDB, with per-island durable state
`("island_state", island_id) -> (tick, bodies)`. claim / renew / **transfer** / release are single
serializable FDB transactions (FDB's commit *is* the agreement). The step commit is **lease-gated
compare-and-set on tick** in one txn — hold the lease AND `committed_tick == prev` — which is the
sole invariant that gives mutual exclusion (no two owners step an island) and no-double-apply (the
thing that makes failover bit-identical). See `lease.py`.

## The three unknowns Stages 2–3 rest on

### 1. Handoff latency — **PASS** (with one caveat)
FDB round-trip for the control-plane ops, single-node loopback, n=400, vs the **15.625 ms** 64 Hz
tick budget:

| op | p50 | p99 | max |
|---|---|---|---|
| renew | 3.76 ms | 5.57 ms | 7.73 ms |
| **transfer** | 4.44 ms | 7.42 ms | 18.46 ms |
| claim (cold) | 4.79 ms | 5.47 ms | 5.47 ms |

Worst p99 (7.4 ms) is **under half** the tick budget → a lease claim/renew/transfer fits inside one
tick. **Caveat:** these are a loopback-single-node *floor*. Production is a cross-AZ `double`-redundancy
commit — add real network + replication latency, and the rare outlier already touched 18 ms (> 1
tick). The transfer (merge path) rides the same commit as a tick's state write, so if a tick must do
*both* a renew and a state commit on the critical path it spends ~2× a commit. **Plan impact: small.**
Keep the renew interval well below the TTL so a renew is never on the tick's hot path, and batch the
merge transfer with the first merged-state commit (one txn, not two).

### 2. Cross-node merge correctness + determinism — **PASS**
One world, two disjoint clusters (8 cubes at x≈−2 = island A, 8 at x≈+2 = island B), each lease held
by a different owner. A cube is thrown from A toward B (vx = 30 m/s). A predictive broad-phase
(swept-AABB, 12-tick lookahead — the wake-graph analogue) watches the two islands:

- **merge predicted at tick 0; first interpenetration at tick 4 → lead = 4 ticks (62.5 ms warning).**
  The merge fires *before* contact, as required.
- At the trigger, island B's lease is **transferred to owner A in one FDB txn (4.3 ms)**; from then A
  steps the **union** in a single combined step.
- Collision resolved: the thrown cube's vx drops across contact (10.5 → 8.1 m/s); **max residual
  penetration 0.033 m** (single Gauss–Seidel impulse pass — shallow but bounded; a real solver
  iterates, this spike does not, and determinism — not solver depth — is the unknown here).
- **Double-run bit-identical:** the whole scenario run twice gives the identical SHA-256 state
  digest. Determinism holds across the merge.

### 3. Deterministic failover — **PASS on correctness, caveat on latency**
Owner B steps island B as a **separate OS process** (`owner.py`), committing (tick, state) each tick.
A **real `SIGKILL`** lands mid-sim (~tick 80). Its lease expires; survivor A claims it, reads the
last FDB-durable (tick, state), and resumes to the target tick.

- **Bit-identical, 3/3 runs:** the resumed digest equals the un-killed baseline digest exactly
  (`4be82f53034a`). The baseline is computed in one subprocess; the failover result is computed
  partly in the killed subprocess (to ~tick 80) and partly inline (80 → 240) — so this is
  **cross-process** bit-identical resume, the strongest determinism evidence here. Durable state +
  deterministic sim is genuinely all that failover needs.
- **Latency caveat — this is the real finding:** time from kill to the survivor's claim ≈ **999 ms**,
  i.e. essentially the **full lease TTL (1000 ms)**. Failover latency is **TTL-dominated, not
  FDB-round-trip-dominated** (the claim itself is ~5 ms). At 64 Hz a 1 s TTL = **~64 frozen ticks**
  on a node death.

## Verdict — is the FDB-island-lease feasible for Stages 2–3 as planned?

**Yes, the mechanism is feasible and the plan's shape holds** — the lease *is* the one primitive,
claim/renew/transfer fit the tick budget, merge is deterministic, and failover resumes
bit-identically from durable state exactly as Stage 3 claims. No wall reshapes the core design.

**One wall shapes an operational parameter, not the architecture:** *failover is correct but not
seamless* — the killed island is frozen for one TTL. Stage 3's "lease expiry → survivor claims"
mechanism is sound, but a plain expiry wait stalls the island for the whole TTL. Two mitigations,
both compositions of the same primitive (no new mechanism):

1. **Short TTL + fast renew** — e.g. TTL 100 ms, renew every 30 ms. Drops the stall to ~100 ms but
   narrows the false-expiry margin; needs the renew off the tick hot path (unknown 1's caveat) and a
   feel for real cross-AZ commit jitter before picking the number.
2. **Warm standby (recommended for a 64 Hz feel)** — a standby owner that *follows* the island's FDB
   state and claims on a **health signal / short expiry** rather than a long timeout, resuming in
   ~one commit (~5 ms + its read). This is the path to sub-tick handoff and is worth a Stage-3
   line item.

Also fold the merge lease-transfer into the first merged-state commit (one txn) so the handoff caveat
never bites.

## Run it
```
spike/5025-island-lease/run_local.sh [all|handoff|merge|failover]
# brings up a scratch fdbserver on :4850 (distinct from weftspun), runs the measurements, tears down.
# needs ~/fdb-fork (fork fdbserver+libfdb_c) and a venv with the `fdb` bindings (A2_PYTHON=...).
```
`evidence/run_local.txt` is a captured run. Files: `sim.py` (deterministic cube sim + islanding +
predictive broad-phase), `lease.py` (the primitive), `owner.py` (the netphysd-ish failover subject),
`measure.py` (the three experiments). **Throwaway** — not the production netphysd.
