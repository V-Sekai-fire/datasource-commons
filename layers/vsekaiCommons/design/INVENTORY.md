# Inventory: the FDB game-authority bet (v1)

**Status:** Living · **As of:** 2026-12-16 · **Contributors:** K. S. Ernest (iFire) Lee; V-Sekai

This document inventories the central bet, that the authoritative game world runs on FoundationDB, to reduce
unknown unknowns. Each item carries a tag for how it is known: `[verified]` (run or evaluated this session),
`[measured]` (a number exists), `[repo]` (established in the tree or `AGENTS.md`), and `[design]` (a decision,
not yet proven). A checked box marks a settled fact. An unchecked box marks an open question, followed by the
step that resolves it. The theory is in [LOCKSTEP.md](LOCKSTEP.md), the state contract in
[CORE.md](CORE.md), and the wire operations in [PROTOCOL.md](PROTOCOL.md).

## The claim under test

The authoritative world, meaning state, persistence, and coordination, runs on FoundationDB. The per-client
frame loop runs in the in-memory GuestRV guest. Inputs committed during tick *t* take effect at tick *t+1*, so
a commit has a full tick to land and never sits on a frame deadline. The world scales by instancing systems:
more islands over more FoundationDB roles. This is a design with one measured datum, not a proven result.

## Known knowns

- [x] The FdbLayer was a no-op in-memory stub; the world did not touch FoundationDB before this work. `[repo]`
- [x] Slice 1 replaces the stub with a NativeAPI backend and compiles and links clean under gcc 16 into the `tidepool_server` binary. `[verified]`
- [x] Layers compose through the FoundationDB keyspace rather than by linking one another; the seam for instancing the authority as independent copies exists in `fdb_layer.hpp`. `[design]` `[repo]`
- [x] The storage client (`fdb_layer_fdb.cpp`) uses only the standard NativeAPI and the Tuple layer (`createDatabase`, `Transaction`, `getRange`, read and write conflict ranges, `ApiVersion::LATEST_VERSION`), with no fork-specific symbols, and the fork's additions are confined to `workloads/`, `netphys/`, and `contrib/fz/`. The client is therefore an ordinary FoundationDB 8.0 client (protocol B080, API 800). `[verified]`
- [x] `fdbserver` and `fdbcli` build from one derivation, and all three package outputs resolve to the same store path. `[verified]`
- [x] Determinism is enforced as bit-identical re-step, through key-ordered reads and `std::vector` iteration. This is the invariant deterministic lockstep requires. `[repo]`
- [x] One latency datum exists (netphysd, 2026-12-07): an island steps in 4 to 13 ms and commits in 12 to 14 ms, for about 30 to 40 ticks per second. `[measured]`
- [x] The FoundationDB tunables are confirmed: the client `TIMEOUT` option is free, the roughly 5 second window is `MAX_READ_TRANSACTION_LIFE_VERSIONS`, role counts are set manually, ratekeeper and data distribution adjust to load at runtime, and FoundationDB ships no benchmark-based auto-sizing of roles. `[verified]`
- [x] The commit-latency floor is neither a knob nor a scaling axis; no configuration reduces a single durable commit below a few milliseconds on a replicated cluster. `[verified]`
- [x] The hardware is a Ryzen 7 3800X, with AVX2 as the ceiling and no AVX-512; the build targets `-march=x86-64 -mavx`, free of FMA, so floating point stays bit-identical across machines for the determinism gate. `[verified]`
- [x] Gate tooling exists (`run_fdb_gate.sh` and `run_fdb_cluster.sh`), and the pre-FDB baseline gate passed in this environment. `[verified]`

## Known unknowns

- [x] Slice 1 runs end to end against a real cluster, rather than only compiling: the referee exits 0 with no `SevError`, the browser plays the full loop, and the keyspace is populated. → `run_fdb_gate.sh`. `[verified]` ([2026-12-16 evidence](../evidence/20261216-slice1-end-to-end.md))
- [x] The custom tidepool layer runs correctly on a stock-API FoundationDB cluster with no fork features active (a plain `configure new single memory`, engaging none of FlowRV, hidama, or netphys). This confirms the layer needs nothing fork-specific from the server — a *necessary* condition for sharing a cluster with upstream 8.0.1 (B080, API 800) — but, because it strips the fork features rather than exercising them, it does not by itself demonstrate comingling. → `run_fdb_gate.sh`; planted control: a read of a key the layer does not own returns empty. `[verified]` ([2026-12-16 evidence](../evidence/20261216-slice1-end-to-end.md))
- [ ] Comingling, demonstrated rather than inferred: two independent agents share one keyspace coherently and each reads what the other wrote — a standard tool (stock `fdbcli`) alongside the custom layer, and two instances of the custom layer. This is what shows custom layers coexisting through FoundationDB, as distinct from one client on a stock cluster. → the `fdbcli` readback (partial, read-only) and Slice 1b's cross-proc sighting (full).
- [x] The real-browser playthrough passes against the FDB-backed server at about 20 TICK_END per second. → the browser leg of the gate. `[verified]` ([2026-12-16 evidence](../evidence/20261216-slice1-end-to-end.md))
- [x] The 99th / 99.9th-percentile commit latency, client-measured by `tide_mako` on the single-shard `ssd-rocksdb-v1` quorum: P99 ~17 ms / P99.9 ~18 ms at 8 committers (~935 commits/s), rising with concurrency to P99 ~68 ms at 64. `[measured]` ([evidence](../evidence/20261216-single-shard-capacity.md))
- [x] The scaling curve is strongly sublinear — 64× the committers buys ~2.6× throughput (546→1420 commits/s) while P99 grows ~linearly — and the ratekeeper never throttles (`performance_limited_by` stays `workload`): the first limit is **single-shard commit-pipeline latency**, not a subsystem throttle. The knee is ~16–32 committers (~1,200 commits/s, ~60k mutations/s). `[measured]` ([evidence](../evidence/20261216-single-shard-capacity.md))
- [x] Recovery cost: killing one `fdbserver` halts **all** commits cluster-wide for **~3–4 s** (FDB re-recruits the whole transaction system, so every island freezes together, not just the one that lost a process) before auto-recovery resumes — and only with spare capacity: a 3-process `triple` cluster cannot re-replicate after a loss and stalls unbounded until the process returns. The 3–4 s is a hard freeze every player sees unless the client dead-reckons from the packet `vel`/`accel`; within tolerance only if masked. `[measured]` ([evidence](../evidence/20261216-single-shard-capacity.md))
- [x] The per-tick mutation-volume ceiling is **time-bound, not size-bound**: the single-shard pipeline plateaus at ~50–67k mutations/s, so one commit holds ~330 mutations inside the 64 Hz budget (15.6 ms) and ~1,000–1,200 inside the 20 tps budget (50 ms); no commit failed even at 20,000 mutations (~3–4 MB, well under the 10 MB cap). At 20 tps one shard carries ~2,500–3,350 entity-updates per tick, so 22k-bot parity needs AOI/halo culling, not raw commit volume. `[measured]` ([evidence](../evidence/20261216-single-shard-capacity.md))
- [x] `fdbcli` built from the with-hidama tree behaves identically to the hidama-free build — settled by inspection: `fdbcli` links only `fdbctl`/`fdbclient`/`SimpleOpt`/`linenoise`, never `fdbserver` or the additive `workloads`/`netphys`/`contrib/fz`, and `fdbclient`/`flow`/`fdbrpc` (the libraries it does link) carry no fork symbols (`FlowRV`/`RelEngine`/`HidamaWt`/`namespace netphys`). The additions cannot reach `fdbcli`. The `configure` step on the rocksdb quorum is the runtime confirmation. `[verified]`
- [x] Slice 1b increment 1: `--proc`/`--nproc` recruit instanceable copies against one cluster, the barrier primitives are removed from the seam (coordination is transactions, not markers), and the two-copy gate (`run_two_copy_gate.sh`) is green on a 3-coordinator quorum. `ee53188488`. `[verified]`
- [ ] Comingling across copies, demonstrated: an entity authoritative on one copy seen by another. The old union-world merge is superseded — comingling now rides the RelZone key-range authority model (an entity is authoritative on whichever copy owns the Morton key range containing its key — boundaries as FDB data, not a geometric function; peers enter as halo ghosts). → RZ.1–RZ.2 (the relay stage).
- [x] Authority is **key-range ownership** (RelZone), no proc-0 privilege: a copy owns a contiguous range `[lo,hi)` of the shared Morton-keyed keyspace — like an FDB role owning a shard — whose **boundaries are FDB data**, not a hardcoded function. The fixed geometric-authority *function* (a `geometric_authority(morton)→zone` partition, with `ZoneRange`/`geometric_interest` machinery) was **vetoed and removed** (RISC-V minimalism: a removable constraint is removed); ownership is spatial only because the keys are Morton-ordered, not because a function computes it from position. The fabric ghost and its causal stamp are the **canonical** 100-byte `EntityPacket` and the u64 HLC (48 bits ms + 16 bits counter), per `EntityPacket.lean`/`Hlc.lean` and `contract-entity-packet` — stored stock-readable as tuple attributes, the wire packet produced at the edge. This replaces a bespoke model: the earlier `relzone.hpp` variation was reverted (`5150e9a8d9`), and `Hlc.recv` was added to make takeover monotone (`a7237f2d24`; upstream PR #107 merged, reconciled into the fork at `c65bec8bb6`). The **decision** is settled; its **demonstration** is the comingling-across-copies item below (RZ.1–RZ.2). `[design]`
- [x] The gate cluster runs on `ssd-rocksdb-v1` (both `memory` and `ssd` blocklisted, no fallback): `fdbserver`/`fdbcli` built `-DWITH_ROCKSDB=ON` from the vendored, pinned `rocksdb v11.1.2`, the two-copy gate re-greened on the new engine (`SLICE1B_INC1_PASS`), and `tide_mako` runs its capacity load against it. `[verified]` ([evidence](../evidence/20261216-single-shard-capacity.md))
The remaining authority work follows the evolution ladder **dedicated client-server → relay → sub-island relay**, and the rule is to finish the critical path — each stage — before the next. Stage 1 (a single dedicated server authoritative on FoundationDB, real clients playing) is proven by the items above: VIS green, the world's fabric written to FDB as stock-readable rows. The fabric groundwork the later stages stand on has landed:

- [x] RZ.0 — the canonical fabric contracts live tidepool-side in `layers/tidecaller/server/fabric.hpp`: the 100-byte `EntityPacket` codec, the u64 HLC (`pack`/`unpack`/`lt`/`send`/`recv`), and the stock-readable ent-row tuple value codec — agreeing with `EntityPacket.lean`/`Hlc.lean` and `contract-entity-packet` **by spec, golden-tested, never by including hidama's codec**. The gate `fabric_test` round-trips 64 golden vectors with planted controls (an unlisted class byte drops; a changed field changes the encoding): `FABRIC_RZ0_PASS`. `d77786701a`. `[verified]`
- [x] RZ.1 increment 1 — the dedicated server publishes each live player as a stock-readable fabric row `("tidepool","ent",owner,gid)` = `fabric::encodeEntityValue`, overwritten each tick, cleared with the name on departure; the row reads back through stock `fdbcli` and the VIS gate stays green. `e879fa6952`. `[verified]`
- [x] RZ.1 increment 2a — the ent key is Morton-keyed `("tidepool","ent",morton,owner,gid)` so a key range is a spatial region (a zone's set and a halo band are range reads, a crossing a key move); a cell change clears the prior Morton key in the same commit. Verified: after the gate avatar crosses several cells, exactly one ent row remains for its gid, no stale row; VIS green. `8a6906369a`. `[verified]`
- [ ] **Relay stage, RZ.2:** the concentric-tile-halo ghost read — read-only — each copy reads peers' Morton-keyed ent rows within its halo rings and relays them to its own clients as ghosts, newest per `(key-range, gid)` by HLC, halo-0 fresh and outer rings bounded-stale. This is the relay: a copy fans out to its clients the state another copy authored, read from the shared keyspace. It is also an anti-cheat mechanism (a client is sent only in-halo entities). Touches no authority model. → the critical-path next step; yields the first early browser screenshot.
- [ ] **Sub-island stage, RZ.3:** handoff — a player's authority migrates across copies as its key crosses a range boundary, while its session and outbound port stay pinned to its connect copy (the session/authority split + input queue, RZ.1-2b, is the mechanism). Needs the full `Player` sim-row `("tidepool","sim",owner,gid)` so a copy can step a player whose session is elsewhere; **a bot-specific server path is blocklisted**, so the sim-row is the only non-session route. → after the relay stage.
- [ ] The process model past instanceable copies, and when `tidecaller/` and `vsekaiCommons/` drain to empty. `[design]` — deferred; not in the capacity checkpoint.
- [ ] The second port: the client-facing HTTP/3 (QUIC) webserver, versus the current raw-UDP and ws-to-UDP bridge. `[design]` — deferred; not in the capacity checkpoint.

## Where unknown unknowns hide

Surprises are most likely on surfaces the current setup cannot show.

- Simulation versus a real cluster. Sim2 models commit latency rather than paying it in wall-clock time; a real cluster pays real latency, fsync, and recovery. Running against a real `fdbserver`, even a one-box memory cluster, is the first check that reveals them.
- One box versus many machines. A loopback cluster cannot show cross-node latency, coordinator failover, or network partitions; those appear only on more than one machine.
- A short gate versus a soak. Twenty seconds hides storage garbage collection, data-distribution movement, and slow memory growth.
- Median versus tail, and happy path versus failure. Averages look healthy up to the knee; the deliberately hostile run surfaces the tail and the recovery stall.
- Light load versus saturation. The one measured island is unsaturated, so behavior near the knee is unknown until the sweep drives the cluster there.

## Next measurements — the checkpoint: parity with the MMO competition

**Finish line.** The MMO-competition entry (tidepool-fire) stands on a demonstrated capacity claim. V-Sekai
Commons reaches parity when the one-shared-world authority carries the same kind of desk evidence, gathered
on the `ssd-rocksdb-v1` quorum: p99/p999 commit latency under load, the role-scaling curve and the first
subsystem to saturate, the per-tick mutation-volume ceiling, the recovery stall, and a cross-copy N-instance
capacity figure — collected into one evidence doc, the way the Slice 1 pass was. Each item below runs on a
harness that already exists (`tide_mako`, `measure_fdb.sh`, `run_fdb_cluster.sh`, `run_two_copy_gate.sh`). The
RocksDB-enabled `fdb-tools` build (RZ.pre) is **done**, and the capacity numbers below were measured with
`tide_mako` on the `ssd-rocksdb-v1` quorum ([evidence](../evidence/20261216-single-shard-capacity.md)).
Nothing is claimed until it is run — no number is inferred.

1. [x] `run_fdb_gate.sh`: Slice 1 end to end against real FoundationDB (referee, browser, and keyspace readback) — passed 2026-12-16 at commit `c813c88fb6` ([evidence](../evidence/20261216-slice1-end-to-end.md)). The cluster was a plain `configure new single memory`, so the pass also confirms the custom layer needs nothing fork-specific — a necessary condition for comingling with upstream 8.0.1, though not a demonstration of it. (The checkpoint re-runs on `ssd-rocksdb-v1`, the engine the capacity numbers are measured on.)
2. [x] `run_fdb_cluster.sh`: roles instance beyond the `single` floor — the gate now stands up a 3-coordinator quorum. `[verified]`
3. [x] RZ.pre: the quorum runs `triple ssd-rocksdb-v1` and both existing gates re-greened on it; `tide_mako` loads it. `[verified]`
4. [x] Client-measured commit-latency percentiles (P99/P99.9) via `tide_mako` — the per-commit histogram the evidence README named as the instrument to build, not the coarse `status json` probe. `[measured]`
5. [ ] Slice 1b: N instances, with two seeing each other. Increment 1 (recruit by `--proc`/`--nproc`, two-copy gate green) is done; the remaining cross-copy sighting is now the RelZone key-range authority + halo-ghost relay path (RZ.1–RZ.2), not a union merge.
6. [x] The sweep and the kill: `tide_mako` committer and density sweeps gave the scaling curve, the saturating limit (single-shard commit latency, not a throttle) and the per-tick mutation ceiling; a mid-run process kill gave the ~3–4 s **cluster-wide** recovery freeze (and the finding that a 3-process `triple` cluster cannot auto-recover a loss at all). `[measured]` ([evidence](../evidence/20261216-single-shard-capacity.md))
