<!--
SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>
SPDX-License-Identifier: MIT
-->
# RFD66606-5027 — warm standby: sub-tick failover without split-brain

Follow-on de-risk spike for the one wall spike 5025 hit: TTL-expiry failover froze a killed island
for ~**999 ms** (= the full lease TTL ≈ 64 ticks @ 64 Hz). This spike proves (or bounds) the **warm
standby** fix: a standby that claims on a **health signal**, with a **monotonic-epoch fence** as the
split-brain guard. Reuses the 5025 apparatus — scratch fork `fdbserver` (7.3.82) on its own ports
(never weftspun 4700/8200/8210), the deterministic sim, union-find islanding (a stand-in for the
guest's union-find over AABB overlap, `sleepIslandPass`), the lease. Self-cleaning `run_local.sh` with **PID-scoped kills** (no
`pkill` — that tripped an exit-144 on this desk).

## What was added to the primitive
- **Heartbeat** — the owner writes `H(island) -> (owner, epoch, seq, wall_ms)` every tick, folded
  into the fenced commit (liveness == progress).
- **Warm standby** — watches the heartbeat on its **own monotonic clock**; after `miss_ms` of no
  `seq` advance it declares the owner dead and claims. It arms its death-watch only after seeing one
  live heartbeat (else it would race the owner's own startup).
- **Epoch fence (the crux)** — the lease carries a monotonic `epoch`; a claim bumps it; **every**
  owner write (`commit_tick`, `beat`) verifies `(owner==me AND epoch==my_epoch)` *in the same
  serializable FDB txn as the write*. A superseded owner's writes are rejected — nothing applied.

## Two harnesses
- **Python** (`measure.py`, `owner_hb.py`, `standby.py`) — the **latency benchmark**: real OS
  processes, real `SIGKILL`, cross-process monotonic timing. `evidence/run_local.txt`.
- **Lean** (`lean/WarmStandby.lean`) — the **correctness gate**, driving live FDB through the repo's
  own `FdbStorage` C-ABI adapter (the record-layer seam), in the project's oracle language. The sim
  is deterministic fixed-point integers, so bit-identical is exact. `lean/evidence/run_lean.txt`.
  (Latency stays in Python by design — it is a benchmark, not an invariant, and needs OS-process
  SIGKILL timing; this mirrors the repo's existing split of Lean gates vs Python perf spikes.)

## Results

### Split-brain: the epoch fence has no window — **PASS** (Python and Lean)
Two threads race a **stale-epoch** and a **current-epoch** commit on the *same tick*, 200 rounds.
Every round: exactly one writer lands, the stale one is rejected, the tick advances by exactly one.
**Double-writes = 0 / 200** in both harnesses. The commit and the epoch check are one serializable
txn, so there is no interval in which both can write — FDB's serializability closes it for free.

### False positive (alive-but-slow owner) — **PASS**, and it is *safe*
Owner stays alive but goes dark for 5× the miss threshold; the standby (wrongly) claims (epoch 2).
When the owner resumes, its next commit is **fenced** (`stale-epoch`, wrote nothing) and it steps
down. Sole owner after = the standby; resume still **bit-identical** to baseline. A false positive
costs only a spurious, correct handoff — never split-brain.

### Returning owner — **PASS**
A `SIGKILL`ed owner restarts believing it still holds epoch 1, tries to resume → **fenced**, writes
nothing, steps down / re-registers as standby. (Lean: `wrote=false reason=fenced:stale-epoch`.)

### Deterministic resume — **PASS**
Survivor claims (epoch bump) and resumes from the FDB-durable state; final digest **bit-identical**
to the un-interrupted baseline (Python cross-process digest match; Lean exact fixed-point digest
`3941765339699849285 == 3941765339699849285`).

### Failover latency on the health-signal path — **PASS on bit-identity, but NOT sub-tick**
Real `SIGKILL`, owner heartbeat every ~0.5 ms, standby poll 0.3 ms, miss-threshold swept:

| miss_ms | detect | claim | resume₁ | **TOTAL** | bit-identical |
|---|---|---|---|---|---|
| 5  | 41.1 ms | 8.4 ms | 5.3 ms | **54.9 ms** | yes |
| 8  | 25.3 ms | 4.8 ms | 5.6 ms | **35.7 ms** | yes |
| 15 | 30.7 ms | 4.3 ms | 3.9 ms | **38.9 ms** | yes |

Best ~**30–36 ms** (miss 5–8 ms) — a **~28–34× improvement** over 5025's 999 ms — but **~2 ticks,
not sub-tick (<15.6 ms)**. The **claim+resume** path is itself near-sub-tick (~5–10 ms); the
residual is **detection**, floored by the heartbeat cadence + miss threshold. This is the *cold*
standby: after detection it must **replay the gap ticks** to catch up to real time.

### Ghost (hot shadow) / neighbour-island standby — **PASS** (answers "another island or a ghost?")
A **ghost** is a hot shadow: it steps the island's deterministic sim in **real time**, staying
bit-identical to the live owner, but never commits while the owner holds the lease. On a missed
beat it does a fenced claim and **adopts its own current state in one checkpoint** — no gap replay.
Measured: the owner was killed leaving durable **tick 60**; the ghost's shadow was already at
real-time **tick 68** (it kept stepping through the ~48 ms detect+claim gap):

- **catch-up a cold standby would replay = 8 ticks; the ghost replayed 0** (one checkpoint).
- ghost state at tick 68 **bit-identical** to a clean replay to tick 68 (determinism → the one-shot
  checkpoint is correct).
- **durable authority handoff = claim + checkpoint ≈ 9.9 ms → sub-tick.**
- the island **never froze** — the ghost was producing the current state the whole time.

"**Another island**" is simply *where the ghost lives*: a co-located neighbour island's owner hosts
the shadow (the merge mechanism in reverse — one node already able to step two islands), so the
heartbeat read is local and the shadow is cheap. "Another island" and "a ghost" are the same answer.

## Verdict — does the warm standby give sub-tick failover without split-brain?

**Split-brain: solved, unconditionally.** The epoch fence has no window (200/200, two harnesses,
live FDB). Exactly one owner can write an island at any instant; superseded and returning owners are
rejected and step down; resume is bit-identical. This is a clean composition of the lease primitive —
no new consensus.

**Sub-tick, cold standby: no (detection-bound).** Cold failover drops from ~999 ms to ~**30 ms**
(~34×) but is ~2 ticks, not sub-tick. The limiter is **detection**: a standby cannot detect death
faster than the owner proves liveness, and each beat is an FDB commit (on prod cross-AZ a commit is
itself ~a tick, so that floor **rises**). The cold path also pays a **catch-up replay** of the gap
ticks after it claims.

**Sub-tick, with a ghost: effectively yes — the question "another island or a ghost?" is the fix.**
A hot ghost (shadowing in real time, cheaply hosted on a neighbour island's owner) changes what the
detection latency *costs*:

1. **The island never freezes.** The ghost produces the current authoritative-candidate state the
   whole time, so detection latency is no longer a *gameplay* stall — it is only a lag in flipping
   *durable authority*, which clients do not see.
2. **The durable handoff itself is sub-tick (~9.9 ms):** fenced claim + one checkpoint, with **zero
   catch-up** (measured: ghost at real-time tick 68 vs the dead owner's durable tick 60 — 8 ticks a
   cold standby would replay, the ghost replays 0), bit-identical.
3. **Detection stays the one true floor, but it stops mattering for the player.** Pushing detection
   to true sub-tick still needs an **out-of-band health signal** (orchestrator/Fly check, or a direct
   ghost↔owner ping) — the one piece that is *not* a pure composition of the lease — but with a ghost
   you rarely need it, because nothing is frozen while you wait.
4. **The fence makes aggressive detection free of risk.** A false positive is provably safe (only a
   spurious, bit-identical handoff), so the miss threshold can be tuned as tight as the infra allows.

**Reshaped Stage-3 line item:** run a **hot ghost per island on a co-located neighbour owner**
(compose it with the merge path — a node already steps ≥2 islands). Then node death costs a
**sub-tick durable-authority handoff with no visible freeze**, not a frozen island; budget the
detection window (tens of ms) as authority-lag, and add an out-of-band health ping only if that lag
must shrink. This is the same lease primitive plus a deterministic shadow — no new consensus.

## Run it
```
spike/5027-warm-standby/run_local.sh [all|window|failover|falsepos|returning|ghost]  # Python benchmark
spike/5027-warm-standby/lean/run_local.sh                                            # Lean correctness gate
```
Both bring up their own scratch `fdbserver`, run, and tear down. The Lean gate needs `lake`
(toolchain `leanprover/lean4:v4.34.1`) and reuses `Hidama/Adapter/Fdb` (`FdbStorage`) in place.
**Throwaway** — not the production netphysd.
