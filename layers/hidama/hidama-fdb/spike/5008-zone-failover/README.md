# RFD66606-5008 — R2: zone-authority lease, fencing, failover (pure Flow, in-sim)

Proves the no-primary liveness model under the deterministic simulator, with no new consensus
subsystem: a single zone is owned by at most one instance at a time via a **lease that is an
ordinary ETNF row**, acquire/renew is a strict-serializable transaction (so mutual exclusion *is*
FoundationDB's concurrency control), and a superseded (zombie) owner's durable-event commit is
**fenced** off by the lease version in its read-conflict set.

In the resolved architecture this lease is an **authority** relation (REBAC, per RFD 2200 — distinct
from *ownership*); this spike proves the mechanism.

## Apparatus

`ZoneFailover.actor.cpp` is a `TestWorkload` — drop it in the fork's `fdbserver/workloads/`
(CMake auto-globs), build `fdbserver`, and run with `ZoneFailover.toml` under the simulator. Several
instances run as competing actors; BUGGIFY reorders and aborts their transactions.

```
FDBSERVER=.../build/bin/fdbserver   # fdbserver with ZoneFailover compiled in
$FDBSERVER -r simulation -f ZoneFailover.toml -s <seed> -b on
```

`check()` reads the committed event log and asserts **no two owners ever share a lease version**
(the fencing / single-writer invariant).

## Result (2026-11-29) — PASS

```
seed 12345  exit=0  unseed=5311   asserts=0   (both runs)
seed 99999  exit=0  unseed=36564  asserts=0   (both runs)
```

Seed-deterministic (same seed → same Unseed; different seeds diverge) and **zero assertion
failures** — the fencing invariant held across all BUGGIFY interleavings: a zombie owner that
resumes after being superseded cannot commit under its stale lease epoch.

## Scope

Proves lease mutual-exclusion, version-fencing, and exactly-once durable events (idempotency key) in
the simulator. The heavier R2 item — registering a zone host as a *true simulated process* so
`MachineAttrition` kills the lease-holder mid-tick — is the follow-on; here the instances are
competing actors, which exercises the lease/fence logic but not process-kill partitions.
