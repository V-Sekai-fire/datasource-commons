# Commit-path scaling for single-row commits (design rationale)

Durable rationale distilled from spike [`5012`](../../spike/5012-commit-scaling/README.md). The spike
README is the experiment log; this is the decision record. It **empirically checks the plan in
[`scaling-consistency`](scaling-consistency.md) §"400K on ONE logical database" (from the [design](../hidama-design.md))** — the spike's results below match the design's
own predictions.

## Target and non-goal
400K **single-row** commits/s on **one logical DB** (per-commit, not the 4M batched figure).
**Batching rows per commit is a non-goal**, so `rows/s = commits/s` and the per-commit pipeline
(GRV → commit proxy → resolver → tlog fsync) is the hard ceiling to scale.

## Where the writes originate (what the benchmark must model)
The committer is the **zone-sim stored proc** on 6PN / in-process (Flow RISC-V, spikes 5010/5011),
not the player. VR players are across the **WAN**; their latency is absorbed by client-side
prediction + the relay/transport, and no durable commit rides the WAN. So:
- **Server-side `C`** (commit capacity) is scaled by the commit path — this document.
- **Player-side `r`** (how often a player forces an authoritative commit) is a *separate* budget set
  by prediction + interest management, bounded by no FDB role.
- A load generator is a valid proxy for the committer only on the **low pipe** (6PN, sub-ms), because
  the player is always on the far side of it.

## Sizing model (executable)
- `domain/spec/Hidama/Scaling.lean` — capacity model. `required = demand / (ρ·(1−retry)·shardBalance)`;
  role counts `n_cp,n_res,n_tlog,n_ss`. MMO factors (ρ≈0.5 tail SLA, retry, hot-datacenter) inflate 400K
  demand to ~1.48M provisioned → ~223 processes.
- `domain/spec/scaling.mzn` — cost-optimal fleet (MiniZinc-**optimal**, not empirically proven: ~14× perf-16x,
  ≈ $13.86/hr) and a budget-capped prototype planner.

> **⚠ The fleet size and $/hr are a planning artifact, not a measurement — and the evidence below
> contradicts them.** The MiniZinc fleet is only as good as its service-rate constants (`mu_cp=100k`,
> `mu_ss=150k/s`, …), and those are **uncalibrated placeholders**: the whack-a-mole rounds never drove
> the store to CPU saturation, so they "do not pin absolute µ" (see §Round 1). In **every** measured
> run the **store was never the bottleneck** — 6 nodes / 24 processes carried ~13K commits/s with the
> busiest process at **≤40% CPU**, and the all-`shared-cpu-1x` stack carried ~9.6K at **≤34%**. That is
> flatly inconsistent with needing 223 dedicated cores. Read the 223-process / 14× perf-16x fleet as an
> **upper-bound sketch over conservative constants**, not a provisioning target: the true store ceiling
> (and the single-sequencer wall above it) is unmeasured in both directions, and the machine count that
> actually scales with players is the committer / zone-sim tier (M2), which this model does **not** size.
> Calibrating `mu*` against a saturation run is the open task — spike 5013 step C4.

## Measured whack-a-mole (spike 5012, the hosting provider's private network, MMO VR-player load, 600 committers)
| commit path | commits/s | p99 |
|---|---|---|
| cp=1 res=1 log=1 | 796 | 9,109 ms |
| cp=2 res=1 log=2 | 1,963 | 2,247 ms |
| cp=4 res=2 log=3 | 2,680 | 273 ms |
| cp=4 res=4 log=4 | 2,712 | 274 ms |
| cp=6 res=4 log=6 | 2,602 | 284 ms |

Scaling the commit path cp=1→4 gave **3.4× throughput and 33× lower p99** — the commit path is the
first, whackable mole, and it scales ~with proxy count: this **validates the model's structure**
(`min(n_cp·µ_cp, …)`). It does **not** pin absolute `µ_cp`: by cp=4 the run is **offer-bound** (2
clients, 600 players each ~273 ms/commit; proxies never CPU-saturated), so ~2,700/s is a client-offer
plateau, not the proxies' ceiling, and cp=6 regresses only because storage is starved on 24 procs. A
real per-proxy `µ_cp` needs more committers (more clients / the in-store committer) to saturate the
proxies — the model's `µ_cp` stays a planning constant until then.

**Reading the signal:** `performance_limited_by` stayed `workload` the whole time — it is **not** a
"not limited" flag; it means ratekeeper isn't throttling. The real bottleneck showed up as **p99**
(9 s at cp=1). Read the mole from the latency/throughput *response* to scaling a role, not from that field.

### Round 2 — the GRV path (and more committers)
Round 1 left `grv_proxies=1`, but every commit first needs a read-version from a GRV proxy (RFD §"400K":
~2 FDB ops/commit = read-version + commit, "a scaled GRV path"). Holding the commit path at
`cp=4 res=2 log=3` and doubling the load to **4 clients / 1,600 VR-player committers**, scaling GRV:

| grv_proxies | commits/s | p99 (max) |
|---|---|---|
| 1 | 2,084 | 6,307 ms |
| 4 | **5,370** | 393 ms |
| 8 | 5,204 | 451 ms |

GRV 1→4 gave **2.6× throughput and 16× lower p99**, and broke clean past round 1's ~2,700 plateau —
so that plateau was **GRV-starved**, exactly as the RFD's "scaled GRV path" predicts. Knee at grv=4
(grv=8 regresses, co-starving other roles on 24 procs). **Two rounds together: 796 → 5,370 commits/s,
p99 9 s → ~400 ms**, from scaling *commit proxies + the GRV path* — the RFD's exact recipe.

The remaining limit is still **more committers** (the plateau moves with client count; a serial writer
is round-trip-bound ~1,000 commits/s per RFD §, so 400K is reached by launching many writer instances,
not a faster one), bounded finally by the sequencer/hot-key wall. Not yet measured: the per-proxy/
per-GRV absolute `µ` (needs CPU saturation) and the sequencer ceiling (needs enough committers to reach it).

### Round 3 — the committer tier (the terminus)
Commit path fully provisioned (`cp=4 grv=4 res=4 log=4`), ramping client machines:

| committers | players | commits/s | p99 (max) | max node CPU |
|---|---|---|---|---|
| 2 | 800 | 867 | 10.0 s | 6% |
| 4 | 1,600 | 4,012 | 6.2 s | 9% |
| 6 | 2,400 | 5,953 | 9.2 s | **36%** |

Throughput tracks committer count; the busiest node only reaches **36% CPU at 2,400 flat-out players**.
So within affordable scale the bottleneck is the **committer/sim tier**, not FDB — the mole has walked
up out of the storage layer. **This is the terminus:** the store scales as the RFD predicts (commit
proxies + GRV whacked, throughput follows committers), and the next thing to build/scale is the
**zone-sim / logic tier (M2)**, which does not exist yet. The mole now lives in the M2 milestone.

### Round 4 — committer saturation (still committer-bound)
Pushing to 16 client machines on the same 6-node / 24-proc cluster: 8→4,028, 12→10,439, 16→**12,929
commits/s** (p99 ~6–9 s), with the busiest *process* at only **40%** of its core. The store never
became the wall — throughput flattens (12→16: +24% for +33% committers) on the **client tier**, not
FDB. This also proves **over-provisioning**: `performance-4x` cores sat at ≤40% while the bottleneck
was the cheap committer side. Routine rounds should use cheaper presets (shared-cpu / fewer nodes);
dedicated cores are worth it only for a deliberate saturation run.

### Lowest-cost machines (shared-cpu-1x) — ~4× cheaper per commit/s
All-`shared-cpu-1x` stack (6 tiny nodes @ 1 proc each + 18 tiny clients): 12→6,003, 18→**9,629
commits/s**, busiest process ≤34% (the 6-client rung was cold-start noise). That is ~74% of round 4's
throughput at **~¼ the cost**:

| topology | commits/s | $/hr | commits/s per $/hr |
|---|---|---|---|
| round 4 — 6× performance-4x + 16 clients | 12,929 | ~$1.43 | ~9,000 |
| lowest-cost — 6× + 18 shared-cpu-1x | 9,629 | ~$0.26 | **~37,000** |

The **machine-count bottleneck is the committer (client) tier on cheap hardware too** — the burstable
cluster idles at ≤34%. So scale by adding cheap committer machines; `performance-*` cores buy almost
nothing at these rates. (Confirms Maebbie's scale-down: ~4× better $/throughput on the cheapest preset.)

## Terminology (aligned with FoundationDB)
- **zone** — one **world instance** (social-VR), ~83 players. (Distinct from FDB's `locality_zoneid`
  fault domain.)
- **datacenter** (= **region**) — the deployment unit (an FDB datacenter / a hosting region, e.g. `iad`).
  The game runs in **one datacenter = one logical database**.
- **FDB key-range** — FDB's internal, auto-managed key-range (FDB's own term). Not a datacenter, and
  invisible to the game.

**Multiple datacenters (multi-region) is a NON-GOAL** — one datacenter, one logical database, a single
relational store (RFD: "not sharded into many"). So there is no "add a datacenter" lever: the single
logical DB's sequencer version-rate is the hard product ceiling, and the only way to raise it is
keyspace design (no hot keys).

## Cost model — players / $hr / zone / datacenter
**Scope: one datacenter — multi-datacenter is a NON-GOAL.** The whole game lives in a single logical database, so
the per-datacenter figures below are the **system** figures and the single logical DB's **sequencer
version-rate is the hard product ceiling** — there is no scaling past it by adding datacenters. That
ceiling is the one number still to measure (the spike was offer-bound, never reaching it). Hot-key
avoidance is mandatory: with one datacenter a contended key cannot be escaped by adding datacenters.

Per **datacenter** (= one logical DB, spread internally across FDB storage teams): commit rate = players × r
(r ≈ 10 Hz sustained, RFD). One logical DB sustains ~400K commits/s (RFD gate) up to ~1.25M on a tuned
cluster, bounded by its **single sequencer's version rate**.

| metric (store side) | value |
|---|---|
| players/datacenter | ~40K (10 Hz) → ~100K (interest-managed / pushed to ~1M commits/s) |
| zones/datacenter | ~480 – 1,200 (÷ ~83) |
| $/hr/datacenter | ~$0.95 (400K ≈ 20% of a 13-node) → ~$2.4 (1M ≈ ½ cluster) |
| players per store-$/hr | ~21K–42K |
| $/hr/zone | ~$0.0025–0.005 |

Prices use the hosting provider's real rates (iad, USD): performance-4x **$0.1833/hr** (8 GB incl.), performance-8x
**$0.3667/hr** (16 GB), performance-16x **$0.7334/hr** (32 GB), shared-cpu-4x **$0.0122/hr** (1 GB
incl.); extra RAM **+$6/GB-mo** (≈$0.0082/GB-hr); volumes $0.15/GB-mo; 6PN/IPv6 free, same-region
transfer free. The $/hr/datacenter above assumes performance-8x FDB nodes; a 13-node cluster is ~$4.77/hr.

~21–42K players per store-$/hr **up to the single logical DB's sequencer ceiling** — the hard cap, since
multi-datacenter is a non-goal (no "add a datacenter" to grow past it). Un-calibrated: that sequencer ceiling
(needs a saturating run) and the **zone-sim tier $/hr** (the dominant, un-built M2 multiplier). Store
cost alone is a small fraction.

**Spike run cost (real):** cluster 6× performance-4x = $1.10/hr, which the rounds showed over-provisioned
(≤40% CPU); clients shared-cpu-4x@2 GB = $0.02/hr each. Routine rounds belong on shared-cpu
(cluster ≤$0.1/hr) — reserve performance-* only for a deliberate CPU-saturation run.

## The whack-a-mole sequence and where it ends
Add the limiting role, the mole jumps: **commit_proxy → resolver → log_server → storage** (each
`min()` term in the model). The plateau we hit next is **offer-bound** (2 clients/600 players, each
~273 ms/commit) — "need more committers," not a cluster role. Past all of that lie two
**non-scalable** walls on one logical DB:
1. the **sequencer/master** commit-version rate (single-threaded version advancement), and
2. **hot keys** (a contended zone object = one storage server, unsplittable).

That sequencer + hot-key wall is why 400K is a **per-logical-DB** number — and since multi-datacenter is a
**non-goal**, it is the **hard product ceiling**, not a knee to route around. The only lever is
**software**: ETNF/positional keyspace design so no hot key exists and the single logical DB's sequencer
runs as fast as possible. There is no "add a datacenter" escape.

## Oversubscription (commit proxies per core)
`r*` proxies/core helps only while the core is idle during commit waits: optimal `r* ≈ 1 /
(CPU-busy-fraction per proxy)`. 1→2/core wins when **wait-bound**; 2→3/core is usually diminishing +
tail-latency cost. High `r*` is a symptom of a high-latency path; on the low pipe `r* → 1`.

## Using more CPU
The cluster sits at low CPU because it is **latency-bound, not compute-bound** (`T = C/L`,
`CPU ≈ T·cpu_per_commit`). To use the cores: (1) async offer with enough in-flight commits,
(2) remove per-commit latency via the **in-store stored-proc committer** (no client RTT), (3) one
`fdbserver` per core with split roles. Only then does the commit path become CPU-bound and scale by
adding cores.
