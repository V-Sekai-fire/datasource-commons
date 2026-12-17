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
- [ ] The 99th- and 99.9th-percentile commit latency on this system, beyond one lightly loaded island. → a commit-latency probe.
- [ ] The scaling curve, and which subsystem (resolver, transaction log, commit proxy, storage, or ratekeeper) saturates first. → the two-axis sweep over `run_fdb_cluster.sh`, reading `status json`.
- [ ] The cost of recovery: how long a transaction-system recovery stalls every island, and whether that is within tolerance. → kill an `fdbserver` process mid-run.
- [ ] The per-tick mutation-volume ceiling, before commit size or time breaks the tick budget or the transaction limits (about 10 MB, with a 100 KB value cap). → a density sweep.
- [x] `fdbcli` built from the with-hidama tree behaves identically to the hidama-free build — settled by inspection: `fdbcli` links only `fdbctl`/`fdbclient`/`SimpleOpt`/`linenoise`, never `fdbserver` or the additive `workloads`/`netphys`/`contrib/fz`, and `fdbclient`/`flow`/`fdbrpc` (the libraries it does link) carry no fork symbols (`FlowRV`/`RelEngine`/`HidamaWt`/`namespace netphys`). The additions cannot reach `fdbcli`. The `configure` step on the rocksdb quorum is the runtime confirmation. `[verified]`
- [x] Slice 1b increment 1: `--proc`/`--nproc` recruit instanceable copies against one cluster, the barrier primitives are removed from the seam (coordination is transactions, not markers), and the two-copy gate (`run_two_copy_gate.sh`) is green on a 3-coordinator quorum. `ee53188488`. `[verified]`
- [ ] Comingling across copies, demonstrated: an entity authoritative on one copy seen by another. The old union-world merge is superseded — comingling now rides the RelZone geometric-authority model (an entity is authoritative on whichever copy owns its Morton key range; peers enter as halo ghosts). → RZ.1–RZ.2.
- [x] Authority is geometric (RelZone), no proc-0 privilege: boundaries are FDB data, not a hardcoded function. The fabric ghost and its causal stamp are the **canonical** 100-byte `EntityPacket` and the u64 HLC (48 bits ms + 16 bits counter), per `EntityPacket.lean`/`Hlc.lean` and `contract-entity-packet` — stored stock-readable as tuple attributes, the wire packet produced at the edge. This replaces a bespoke model: the earlier `relzone.hpp` variation was reverted (`5150e9a8d9`), and `Hlc.recv` was added to make takeover monotone (`a7237f2d24`; upstream PR #107). The **decision** is settled; its **demonstration** is the comingling-across-copies item below (RZ.1–RZ.2). `[design]`
- [ ] The gate cluster moves off `memory` to `ssd-rocksdb-v1` (both `memory` and `ssd` are blocklisted, no fallback): `fdbserver`/`fdbcli` are being rebuilt `-DWITH_ROCKSDB=ON` from the vendored, pinned `rocksdb v11.1.2` tarball (flake wiring done, hermetic build running), and the two existing gates must re-green on the new engine before it is settled. → RZ.pre. `[design]`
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
harness that already exists (`measure_fdb.sh`, `run_fdb_cluster.sh`, `run_two_copy_gate.sh`). The **single
blocker is the RocksDB-enabled `fdb-tools` build** (RZ.pre, `fdbserver`/`fdbcli` `-DWITH_ROCKSDB=ON`),
compiling now; `fdb_up.sh` is already cut to `configure new triple ssd-rocksdb-v1`. Nothing below is claimed
until it is run — no number is inferred.

1. [x] `run_fdb_gate.sh`: Slice 1 end to end against real FoundationDB (referee, browser, and keyspace readback) — passed 2026-12-16 at commit `c813c88fb6` ([evidence](../evidence/20261216-slice1-end-to-end.md)). The cluster was a plain `configure new single memory`, so the pass also confirms the custom layer needs nothing fork-specific — a necessary condition for comingling with upstream 8.0.1, though not a demonstration of it. (The checkpoint re-runs on `ssd-rocksdb-v1`, the engine the capacity numbers are measured on.)
2. [x] `run_fdb_cluster.sh`: roles instance beyond the `single` floor — the gate now stands up a 3-coordinator quorum. `[verified]`
3. [ ] RZ.pre (the blocker): run on `ssd-rocksdb-v1`. The flake wiring (`880729cb08`) and the `fdb_up.sh` cutover are done; what remains is the `fdb-tools` build to finish and the two existing gates to re-green on the new engine, so an engine latency change is never read as an RZ regression.
4. [ ] A commit-latency probe: the 99th and 99.9th percentiles against one tick.
5. [ ] Slice 1b: N instances, with two seeing each other. Increment 1 (recruit by `--proc`/`--nproc`, two-copy gate green) is done; the remaining cross-copy sighting is now the RelZone geometric-authority + halo-ghost path (RZ.1–RZ.2), not a union merge.
6. [ ] The hostile sweep: ramp islands and roles, kill a process mid-run, and record the tail and the recovery stall. This turns the claim into evidence or refutes it.
