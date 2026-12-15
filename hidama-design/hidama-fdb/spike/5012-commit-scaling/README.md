# RFD66606-5012 — commit-path scaling: single-row commits/s vs the limiting role

Experiment log. The durable rationale (sizing model, the whack-a-mole→sequencer wall, oversubscription,
why 400K is per-logical-DB) is in [`docs/design/commit-scaling.md`](../../docs/design/commit-scaling.md).

**Question.** For the 400K single-row-commits/s target (batching is a non-goal), what bounds commit
throughput, and does it scale the way the Lean/MiniZinc sizing model assumes — with commit-path role
counts?

## Apparatus (re-runnable)
- `commit_gen.py` — pure single-row-commit load (write-only). `mmo_gen.py` — **MMO VR-player** load:
  each thread is a player with a home zone (hotspot-skewed), a REBAC/ownership read, interest reads of
  nearby players, its own authoritative write, and occasional shared-object writes (the conflict source).
- Multi-process support lives in the fly-spike image entrypoint (`WEFT_FDB_PROCS`: one `fdbserver` per
  core, so a VM can host enough processes to recruit many commit proxies/resolvers/logs).
- Harnesses: `run.sh`/`client_scale.sh` (local podman), `local_mmo.sh` (local multi-proc + MMO),
  `fly_mmo.sh` / `fly_whackamole.sh` (real Fly 6PN, auto-teardown). `prototype.mzn` sizes the Fly fleet
  under a $ cap.

## Runs
**Local (podman) — negative result.** 3 nodes capped ~3,000 commits/s with nodes ≤26% CPU; 4 clients
gave no gain, only latency; 9 nodes were *worse* (more bridge hops). `configure commit_proxies=3` could
not recruit on 3 processes. Conclusion: a single-host harness over the loopback bridge is latency-bound
and **cannot measure commit-path scaling** — the cluster never leaves ~5–26% CPU. (`evidence/N3.txt`,
`clients_K4.txt`, `N9.txt`, `local_mmo.txt`.)

**Real Fly 6PN whack-a-mole — the measurement** (`evidence/fly_whackamole.txt`). 6× perf-4x (24 procs,
MiniZinc-sized) + 2 async MMO clients = 600 VR-player committers, flat-out, escalating the commit path:

| commit path | commits/s | p99 |
|---|---|---|
| cp=1 res=1 log=1 | 796 | 9,109 ms |
| cp=2 res=1 log=2 | 1,963 | 2,247 ms |
| cp=4 res=2 log=3 | 2,680 | 273 ms |
| cp=4 res=4 log=4 | 2,712 | 274 ms |
| cp=6 res=4 log=6 | 2,602 | 284 ms |

Scaling the commit path cp=1→4 gave **3.4× throughput and 33× lower p99** → the commit path is the
first, whackable mole, and on 6PN it is genuinely CPU/pipeline-work, not bridge latency. Plateau ~2,700
at cp=4 (cp=6 regresses — storage starved on 24 procs); the next limit is **offer-bound** (2 clients,
each ~273 ms/commit), i.e. "need more committers." `performance_limited_by` read `workload` throughout —
that is ratekeeper-not-throttling, not "unlimited"; the mole showed up as **p99**.

**Round 2 — the GRV path** (`evidence/fly_whackamole2.txt`). Fixing `cp=4 res=2 log=3` and doubling to
4 clients / 1,600 VR-player committers, scaling `grv_proxies` (round 1 left it at 1, though every commit
needs a read-version):

| grv_proxies | commits/s | p99 (max) |
|---|---|---|
| 1 | 2,084 | 6,307 ms |
| 4 | **5,370** | 393 ms |
| 8 | 5,204 | 451 ms |

GRV 1→4 gave **2.6× throughput and 16× lower p99**, breaking past round 1's plateau → that plateau was
**GRV-starved**, as the RFD's "scaled GRV path" predicts. Knee at grv=4 (grv=8 regresses on 24 procs).
**Two rounds: 796 → 5,370 commits/s, p99 9 s → ~400 ms**, from scaling commit proxies + the GRV path.

**Round 3 — committer tier / terminus** (`evidence/fly_whackamole3.txt`). Fully-provisioned path
(cp=4 grv=4 res=4 log=4), ramping client machines: 2→867, 4→4,012, 6→**5,953 commits/s**, with the
busiest node only at **36% CPU** at 2,400 players. Throughput tracks committers; the store is not the
limit. **The mole has walked up to the committer/zone-sim tier — the M2 logic-database milestone** (the
store scales per the RFD; the next thing to build/scale is the sim tier, which doesn't exist yet). See
[`docs/design/commit-scaling.md`](../../docs/design/commit-scaling.md) for the terminology (zone/datacenter/
FDB-storage-datacenter) and the players/$hr/zone/datacenter cost model.

**Round 4 — committer saturation** (`evidence/fly_whackamole4.txt`). 16 client machines on the same
6-node/24-proc cluster: 8→4,028, 12→10,439, 16→**12,929 commits/s** (p99 ~6–9 s), busiest process only
at **40%** of its core. The store still is not the wall — throughput flattens on the client tier, not
FDB. Confirms the cluster is **over-provisioned** (`performance-4x` cores ≤40%): routine rounds should
use shared-cpu / fewer nodes; dedicated cores only for a deliberate saturation run.

**Lowest-cost sweep** (`evidence/fly_lowcost.txt`). All-`shared-cpu-1x` (6 tiny nodes + 18 tiny
clients): 12→6,003, 18→**9,629 commits/s**, busiest process ≤34%. ~74% of round 4's throughput at **¼
the cost** → **~37K commits/s per $/hr vs ~9K** on performance-4x (**~4× cheaper**). Bottleneck is still
the committer count; the cheap cluster idles. Scale with cheap committer machines.

## Result
Commit throughput is bound by the **commit-path pipeline** (commit-proxy/resolver/log count), the exact
quantity the model sizes — the cp=1→4 slope (3.4×) **validates the model's structure** on real
hardware. It does not pin absolute `µ_cp`: the ~2,700/s plateau is **offer-bound** (2 clients, proxies
never CPU-saturated), so pinning per-proxy capacity needs more committers. Past the hardware-whackable
roles the series ends at the **sequencer/hot-key wall** (see the design doc) — why 400K is
per-logical-DB and, since multi-datacenter is a non-goal, the hard product ceiling; keyspace design (no hot keys) is the only lever to raise it.
