# Single-shard fabric capacity on real FoundationDB (tide_mako)

**Status:** Record · **Run date:** 2026-12-16 · **Contributors:** K. S. Ernest (iFire) Lee; V-Sekai

The MMO-competition entry stands on a single-shard capacity claim. This record is the matching desk evidence
for the one-shared-world authority: client-measured commit-latency percentiles, the role-scaling curve and
the first resource to saturate, the per-tick mutation-volume ceiling, and the recovery stall — all gathered
with `tide_mako`, the tidepool-fabric load client, against the `ssd-rocksdb-v1` quorum.

**Scope note (metric).** The benchmark ramp is a **concurrent-player count** held under the pass-marks at
20 ticks/s (see `INVENTORY.md` → Definitions), run with the tide client. Everything here is a **write-pipeline
input** to that ramp: `commits/s` is the transaction rate, and `mutations/s` is the challenge's
**entity-updates/s** (= batch × commits/s). The commit-latency percentiles feed the tick-jitter and
input-latency pass-marks. These bound where the player count caps; they are not the score.

## Inventory items resolved

- The 99th / 99.9th-percentile commit latency beyond one lightly loaded island.
- The scaling curve, and which subsystem saturates first.
- The per-tick mutation-volume ceiling.
- The cost of recovery: how long a process-loss recovery stalls commits.
- RZ.pre: the gate runs on `ssd-rocksdb-v1`.

## The instrument

`tide_mako` (`layers/tidecaller/tool/tide_mako.cpp`) is a NativeAPI/Flow load client that writes the canonical
`("tidepool","ent",morton,owner,gid)` rows from `fabric.hpp` — byte-identical to the server's by spec — at a
set entity density and cadence. It reports the way the server and every FDB role do: a `LatencySample`
(a DDSketch at 1% accuracy) logs commit P50/P99/P99.9 to `trace.*.json` each interval, and a final
`TraceEvent` carries the counts. Because it is one g_network with awaited futures, the latency it records is
the **client's own commit-future wall time** — the per-commit distribution the evidence README named as the
instrument still to build, not the coarse `status json` probe. The gate `web/run_tide_mako_gate.sh` reads the
trace the same `python3 -I` / stdlib-`json` way `measure_fdb.sh` does.

**Honest scope.** This is client-measured commit latency, not a server-side per-role histogram. It is a
**single shard** (one owner, keys in one contiguous Morton range FDB keeps as one shard at this size), which
is the competition's claim. It is **one box** (loopback), so it shows no cross-node latency, coordinator
failover across machines, or network partition — the surface where unknown unknowns still hide.

## Build and cluster

- Binaries: `fdbserver`/`fdbcli` from `/nix/store/jn1rryf2sz12gvar871sci8xcah8g3vc-foundationdb-vsekai-fdbtools-8.0.1`
  (`.#fdb-tools`, `-DWITH_ROCKSDB=ON`). `tide_mako` built from commit `4ce73e439f` against `.#fdb-runtime`
  (gcc, `-O2 -mavx2`).
- Machine: Ryzen 7 3800X, AVX2 ceiling. Engine: `ssd-rocksdb-v1` (no `memory`/`ssd` fallback).
- Cluster: `web/fdb_up.sh` — **three coordinators** (minimum non-Byzantine consensus) throughout. The
  capacity sweeps ran on the 3-process cluster; the recovery test ran with `FDB_PROCS=5` (triple needs spare
  capacity to re-replicate after a loss — see Recovery).

## Commands

```
# capacity sweeps (3 coordinators, 3 processes)
FDBSERVER=.../fdbserver FDBCLI=.../fdbcli web/fdb_up.sh <work>
# scaling: tide_mako at committers 1,2,4,8,16,32,64 (entities 4000, batch 50, 5s, unpaced),
#          status json sampled mid-run for cluster.qos.performance_limited_by.
# density: tide_mako at committers 1, batch 50..20000 (entities 40000, 5s, unpaced).
# recovery (3 coordinators, 5 processes): FDB_PROCS=5 web/fdb_up.sh <work>;
#          tide_mako 22s, kill one non-coordinator fdbserver at t+8s, read per-second commit intervals.
web/fdb_down.sh <work>
```

## Result — commit latency and scaling (3 processes)

Raw: [raw/20261216-tide_mako-scaling.csv](raw/20261216-tide_mako-scaling.csv). Unpaced; each commit is 50
ent-row mutations; P99/P99.9 are the last steady-state 1 s `LatencySample` interval.

| committers | commits/s | mutations/s | P99 | P99.9 | limited by |
|---|---|---|---|---|---|
| 1 | 546 | 27,300 | 2.5 ms | 2.7 ms | workload |
| 2 | 665 | 33,200 | 9.1 ms | 9.6 ms | workload |
| 4 | 807 | 40,400 | 10.8 ms | 14.9 ms | workload |
| 8 | 935 | 46,800 | 18.1 ms | 22.1 ms | workload |
| 16 | 1,122 | 56,100 | 25.4 ms | 29.2 ms | workload |
| 32 | 1,249 | 62,400 | 40.8 ms | 43.3 ms | workload |
| 64 | 1,420 | 71,000 | 68.3 ms | 69.7 ms | workload |

**Reading.** Throughput is strongly sublinear: 64× the concurrency buys ~2.6× throughput, while P99 grows
~linearly — Little's law on a serial single-shard commit pipeline. The ratekeeper never throttles
(`performance_limited_by` stays `workload`, transaction-rate limit stays unset), so the ceiling is
**single-shard commit-pipeline latency, not a cluster throttle**. The knee is ~16–32 committers
(~1,200 commits/s, ~60k mutations/s); past it latency blows the tick budget. The lever to go faster is more
storage teams (more processes/shards), not more committers — on the 5-process cluster the same load opened at
~2,160 commits/s.

## Result — per-tick mutation-volume ceiling (3 processes, 1 committer)

Raw: [raw/20261216-tide_mako-density.csv](raw/20261216-tide_mako-density.csv). One committer, so one commit is
one tick; the ceiling is where P99 crosses a tick budget.

| mutations / commit | commits/s | mutations/s | P99 |
|---|---|---|---|
| 50 | 511 | 25,600 | 2.5 ms |
| 200 | 207 | 41,400 | 9.2 ms |
| 500 | 102 | 50,900 | 20.8 ms |
| 1,000 | 53 | 53,400 | 38.5 ms |
| 2,000 | 26 | 51,200 | 75.4 ms |
| 20,000 | 3.3 | 66,900 | 390 ms |

**Reading.** The single-shard pipeline plateaus at **~50–67k mutations/s** however the mutations are
delivered. The per-tick ceiling is where P99 crosses the budget: ~**330 mutations in one commit at 64 Hz**
(15.6 ms), ~**1,000–1,200 at 20 tps** (50 ms). No commit failed even at 20,000 mutations (~3–4 MB txn), so in
this range the limit is **time (the tick budget), not transaction size** (the 10 MB cap). At 20 tps one shard
therefore carries ~50–67k mutations/s ≈ 2,500–3,350 entity-updates per tick; 22,000 entities changing every
tick is ~7–9× that, so single-shard parity needs AOI/halo culling and delta encoding to keep the
changed-per-tick set under the ceiling (or more shards, which the single-shard claim excludes).

## Result — recovery stall (3 coordinators, 5 processes)

Raw: [raw/20261216-tide_mako-recovery.csv](raw/20261216-tide_mako-recovery.csv). Sustained 8-committer load;
one **non-coordinator** process killed at t+8 s, so the coordination quorum stays 3/3 and this measures
transaction-system recovery.

```
t+0..7s   ~1,700–2,160 commits/s  (steady)
t+8s      kill one fdbserver -> 3 commits that second
t+9,10,11 0 commits               (recovery: re-recruit the lost roles, re-replicate)
t+12s     611 -> recovers to ~1,100–1,330 commits/s
```

**Reading.** Recovery auto-completes and commits resume after a **~3–4 s stall** — but that stall is a hard
one. During it no commit lands, so the authority does not degrade, it **halts**: every player sees a 3–4 s
freeze. And it is not confined to the island that lost a process: FoundationDB recovery re-recruits the
**entire transaction system** (proxies, logs, resolver), so a single process loss *anywhere* freezes writes
for **every island on the cluster** at once. This is a cluster-wide availability property to design around,
not a per-island cost. The game layer is what can keep the freeze from being a literal dropout: the fabric
packet carries `vel`/`accel` so a client **dead-reckons (coasts)** through the write gap, and the stable
front-door keeps serving extrapolated frames while authority is down — whether that hides ~3–4 s depends on
how far entities drift in that window, which is the next thing to measure. **Precondition, and a finding in
itself:** a 3-process `triple` cluster does *not* survive a process loss at all — with only two processes
left it cannot place three replicas, so it goes unavailable and does not auto-recover until the process
returns (an unbounded stall). Fault tolerance needs processes > replication factor (`FDB_PROCS=5` here);
three coordinators is minimum *consensus*, not minimum *redundancy*.

## Statistic

P99 / P99.9 are the DDSketch tail at 1% relative accuracy over the last full 1 s `LatencySample` interval of
the run (steady state). Throughput and mutation counts are exact tallies over the run's wall seconds.

## Scope and caveats

- Single shard, single box, loopback: no cross-node latency, cross-machine failover, partition, or soak
  effects (GC, data-distribution movement). The deliberately hostile and multi-machine surfaces remain open.
- Client-measured commit latency (the committer's commit-future wall time), not a server-side per-role
  histogram.
- The ratekeeper never engaged in these runs; numbers are the unthrottled commit-pipeline limit, not a QoS
  limit.
