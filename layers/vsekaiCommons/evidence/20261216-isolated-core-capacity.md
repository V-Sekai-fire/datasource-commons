# Isolated-core cross-copy write-pipeline capacity (tide_mako, one machine)

**Status:** Record · **Run date:** 2026-12-16 · **Contributors:** K. S. Ernest (iFire) Lee; V-Sekai

**Scope note (metric).** The benchmark ramp is a **concurrent-player count** held under the pass-marks at
20 ticks/s (see `INVENTORY.md` → Definitions), run with the tide client — not a commit rate. This record
measures a **write-pipeline input** to that ramp: the FDB write throughput of N isolated copies. The numbers
below are commits/s and entity-updates/s (= batch × commits/s), which bound the `commit(changed owned)` term of
the tick and therefore cap players; they are **not** the ramp score itself.

The achievable, architecturally honest way to measure that input on one desk is the system's real scaling unit:
a single-threaded Flow copy pinned to its own physical core, coordinating with its peers only through
FoundationDB — isolated processes, never threads sharing memory. This record measures the aggregate write
throughput and worst per-copy tail latency as the number of such copies scales 1 → 8, with `tide_mako` the
load, against the `ssd-rocksdb-v1` quorum.

Harness: `layers/tidecaller/web/run_isolated_cores_sweep.sh` (`ISO_CORES_PASS`). N `tide_mako` copies, each
`taskset`-pinned to a distinct physical core (logical CPUs 0–7 on the Ryzen 7 3800X; 8–15 are their SMT
siblings), each committing under its own `--owner` (disjoint owner-partitioned keys) into the single shard,
4 committers each, 2,000 entities, 12 s. The native trace (a `TideMakoReport` plus `TideMakoCommit`
LatencySample intervals) is read with `python3 -I` and stdlib json, the same way the rest of the harness reads
FDB json.

## What was measured

| N copies | pinning | aggregate commits/s | worst per-copy P99 | worst conflict rate |
|---------:|---------|--------------------:|-------------------:|--------------------:|
| 1 | own core | 816 | 13.5 ms | 0.00 |
| 2 | distinct cores | 835 | 21.6 ms | 0.01 |
| 4 | distinct cores | 985 | 28.0 ms | 0.01 |
| 8 | distinct cores | 1032 | 45.9 ms | 0.21 |
| 8 | all one core (observation) | 1034 | 39.2 ms | 0.19 |
| 8 | one owner, one cell (control) | 397 | — | 0.64 |

## Findings

1. **Adding isolated copies on more cores barely raises capacity.** The aggregate goes 816 → 1,032 commits/s
   from 1 to 8 copies — 1.26× throughput for 8× the copies and cores. The wall is the **single shard's commit
   pipeline** (~1,000–1,200 commits/s), the same ceiling the single-process committer sweep found
   ([single-shard capacity](20261216-single-shard-capacity.md)), reached here by independent processes instead
   of threads.

2. **The limit is cluster-side, not client CPU.** Eight copies pinned to *one* core (1,034 commits/s) match
   eight copies on *eight* cores (1,032). Commits are I/O-bound awaiting the cluster, so the client cores sit
   idle either way — isolating copies to their own cores does not move the number. The concurrency model
   (processes on cores vs. threaded committers) is irrelevant to the ceiling; the shared single shard sets it.

3. **Owner-partitioning alone does not parallelize; spatial key-range ownership does.** Even with disjoint
   owners the cross-owner conflict rate climbs to 21% at N = 8, because the copies' entities fall in shared
   Morton cells whose guard conflict-ranges collide. Scaling past one shard therefore needs copies to own
   disjoint **spatial key-ranges** (RelZone RZ.3 handoff), not merely disjoint owner ids — which is why the
   critical path routes through RZ.3, and why the real scaling axis is multi-shard, not more cores.

4. **The planted control fired.** Eight copies forced under one owner into one cell collided on the keyspace:
   the conflict rate rose to 0.64 and the aggregate collapsed to 397 commits/s — proving the swept, disjoint
   runs are genuine parallel work, not copies silently serialized by conflicts.

## The write-pipeline ceiling, and the player estimate it bounds

On one shard, N = 8 isolated single-threaded copies sustain **~1,000–1,030 commits/s aggregate** — at batch 50
that is **~50–52k entity-updates/s** — with a worst per-copy P99 of ~46 ms, essentially the single-shard
ceiling reached regardless of how many cores the copies occupy. Converted to the ramp's unit at 20 ticks/s and
one write per player per tick, that caps roughly **~2,600 players write-bound** on one shard. This is a
**write-pipeline input, not the score**: the finish-line figure is the player count the tide client actually
holds under the pass-marks (tick jitter, input latency, coverage, visibility, bytes/player), which this record
does not measure. The takeaway for cores is the same either way — more copies do not buy more single-shard
capacity; the lever is more FDB roles and shards, or (for the ramp) running the player load itself.

## Scope and what is still unmeasured

Single shard, single box, and a **write-pipeline input only** — the player ramp under the pass-marks is not run
here. Real cross-node network RTT, coordinator failover, and partition behaviour still require ≥ 2 physical
hosts. Multi-shard / multi-role scaling (disjoint spatial key-ranges across copies, more commit proxies /
resolvers / TLogs / storage across cores) is the untested lever this record points at; turning the lifted
write pipeline into a higher players-held count means running the tide-client ramp against the scaled cluster.
