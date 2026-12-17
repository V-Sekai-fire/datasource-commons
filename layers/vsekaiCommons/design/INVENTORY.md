# Inventory: the FDB game-authority bet (v1)

**Status:** Living · **As of:** 2026-12-17 · **Contributors:** K. S. Ernest (iFire) Lee; V-Sekai

This document inventories the central bet, that the authoritative game world runs on FoundationDB, to reduce
unknown unknowns. Settled facts live in **Settled** (one line each, pointing to the evidence doc that holds
the detail); open questions live in **Open backlog**, each with the step that resolves it and a tag for how it
is known: `[measured]` (a number exists), `[repo]` (established in the tree or `AGENTS.md`), `[design]` (a
decision, not yet proven). The theory is in [LOCKSTEP.md](LOCKSTEP.md), the state contract in
[CORE.md](CORE.md), and the wire operations in [PROTOCOL.md](PROTOCOL.md).

## Definitions — the benchmark ramp vs. our desk measurements (read before any capacity number)

The MMO competition scores one thing: the **concurrent-player ramp**. A run starts at 1,000 players (bots are
real client sessions, [[no-bot-specific-path]]), adds 1,000 every minute, and the score is the highest count
that **holds for 5 minutes** under the pass-marks at **20 ticks/s** — tick jitter (p95 < 50 ms, p99 < 100 ms),
input latency (MOVE → ack, USE → RESULT; p95 < 100 ms, p99 < 150 ms), coverage (≥ 99% connected, missed +
dropped < 0.5%, ≥ 99.9% of HELLOs welcomed < 2 s), visibility (≥ 99.9% of checks, ≤ 0.01% of records beyond
155.5 units), exact rules (≤ 0.2% wrong), and a load budget of ≤ 100 KB or ≤ 100 datagrams per player per
second (the reference game peaks ~57 KB). Source: the challenge `CORE.md` ramp.

**A player is one owned entity.** So the per-tick cost model in [CORE.md](CORE.md) — linear in owned entities
and in cores — is a *player-capacity* model: it predicts where the ramp caps. Everything measured on the desk
is an **input** to that player count, never the score itself:

- **FDB write-pipeline throughput** — `commits/s` (the transaction rate) and **entity-updates/s = mutations/s
  = batch × commits/s** (the challenge's "entity updates"). Single shard: ~1,000–1,340 commits/s ≈ ~50–67k
  entity-updates/s. This bounds the `commit(changed owned)` term of the tick.
- **commit-latency p99/p999** — feeds the tick-jitter and input-latency pass-marks.
- **per-copy step CPU** within the tick budget, and **bytes/player** against the load budget.

Converting an input to the ramp: a copy's player ceiling ≈ entity-updates/s ÷ 20 Hz ÷ writes-per-player-per-
tick, also bounded by step CPU, bytes/player, and the latency marks — whichever binds first. Across cores,
players scale ~linearly until the shared FDB write pipeline or cross-copy coordination caps them. When an item
below says "capacity figure," it means a **player count** (or an input explicitly labelled as such) measured
against these marks — never a bare commits/s or entity-updates/s number.

Our tide client (`bot/tidepool_bot.cpp`, the referee) is compatible with this ramp: it connects and holds real
player sessions at 20 ticks/s, so the ramp is **run directly on our own harness**, not approximated. A capacity
item is therefore done when the tide client reports a **players-held count under the marks**; `commits/s` and
`entity-updates/s` stay only as the write-pipeline inputs that explain where that count caps.

## The claim under test

The authoritative world, meaning state, persistence, and coordination, runs on FoundationDB. The per-client
frame loop runs in the in-memory GuestRV guest. Inputs committed during tick *t* take effect at tick *t+1*, so
a commit has a full tick to land and never sits on a frame deadline. The world scales by instancing systems:
more islands over more FoundationDB roles. This is a design with one measured datum, not a proven result.

## Settled (the detail lives in the linked evidence)

**Stage 1 — a single dedicated server authoritative on FoundationDB, real clients playing — is proven** (VIS
green, the world's fabric written to FDB as stock-readable rows). The groundwork the later stages stand on:

- The `FdbLayer` was a no-op in-memory stub; Slice 1 replaced it with a real NativeAPI + Tuple-layer backend
  (`fdb_layer_fdb.cpp`), an ordinary FoundationDB 8.0 client (protocol B080, API 800) with no fork-specific
  symbols; layers compose through the keyspace, not by linking. Slice 1 runs end to end on a real cluster
  (referee exit 0, browser plays, keyspace populated) and on a stock-API cluster with no fork features active.
  ([slice1 evidence](../evidence/20261216-slice1-end-to-end.md))
- `fdbserver`/`fdbcli` build from one derivation; `fdbcli` links no fork symbols. Determinism is bit-identical
  re-step (key-ordered reads, `std::vector` iteration). Hardware is a Ryzen 7 3800X (AVX2 ceiling, `-mavx`, no
  FMA, bit-identical FP). `[repo]` `[verified]`
- The gate cluster runs on `ssd-rocksdb-v1` (both `memory` and `ssd` blocklisted): `fdbserver`/`fdbcli` built
  `-DWITH_ROCKSDB=ON` from the pinned `rocksdb v11.1.2`, on a 3-coordinator `triple` quorum (`fdb_up.sh`,
  default 4 processes — triple needs ≥4 to re-replicate after a loss).
- **Capacity inputs (single shard, `tide_mako` on the rocksdb quorum)**: ~1,000–1,340 commits/s ≈ ~50–67k
  entity-updates/s; commit latency P99 ~17 ms at 8 committers rising to ~68 ms at 64; the scaling curve is
  strongly sublinear (64× committers → ~2.6× throughput) and the ratekeeper never throttles — the first limit
  is single-shard commit-pipeline latency, not a subsystem. The per-tick ceiling is time-bound (~1,000–1,200
  mutations per commit at 20 tps), not size-bound. ([single-shard evidence](../evidence/20261216-single-shard-capacity.md))
- **Recovery cost**: killing one `fdbserver` halts all commits cluster-wide for ~3–4 s (the whole transaction
  system re-recruits), so instancing copies buys authority independence, not failure isolation. Within the
  tick-jitter mark only if the client masks it (see the recovery-freeze item in the backlog).
- **Cross-copy capacity on isolated cores**: N single-threaded copies pinned one-per-core lift the aggregate
  only 816 → 1,032 commits/s for N = 1 → 8, and 8-on-1-core matches 8-on-8 — the wall is the single shard's
  commit pipeline, not client cores; cross-owner conflict reaches 21% at N = 8 (shared Morton cells), so
  scaling needs disjoint spatial key-ranges. ([isolated-core evidence](../evidence/20261216-isolated-core-capacity.md))
- **Instanceable copies (Slice 1b inc 1)**: `--proc`/`--nproc` recruit copies against one cluster; coordination
  is transactions, not barriers; the two-copy gate is green (`run_two_copy_gate.sh`). `ee53188488`.
- **Authority is key-range ownership (RelZone)**: a copy owns a contiguous `[lo,hi)` range of the shared
  Morton-keyed keyspace — like an FDB role owning a shard — whose boundaries are FDB data. The fabric ghost
  and its causal stamp are the canonical 100-byte `EntityPacket` and the u64 HLC, stored stock-readable as
  tuple attributes (`EntityPacket.lean`/`Hlc.lean`/`contract-entity-packet`), the wire packet produced at the
  edge; `Hlc.recv` makes takeover monotone (upstream PR #107, reconciled at `c65bec8bb6`).
- **RZ.0** — the canonical fabric contracts live in `server/fabric.hpp` (the 100-byte codec, the HLC, the ent-
  row tuple codec), agreeing with the Lean spec by golden test, not by including hidama's codec
  (`FABRIC_RZ0_PASS`, `d77786701a`). **RZ.1** — the server publishes each live player as a stock-readable,
  Morton-keyed ent row `("tidepool","ent",morton,owner,gid)`, cleared on a cell change in the same commit, one
  row per gid after a crossing (`e879fa6952`, `8a6906369a`). **RZ.2 relay** — each copy reads peers' ent rows
  read-only and relays them as halo ghosts (newest per gid by HLC); a copy-0 client renders a copy-1 player,
  and the `--no-relay` control leaves it blind (`run_relay_gate.sh` RELAY_GATE_PASS, `00c5cab337`). **RZ.3 inc
  1** — the `Player` sim-row codec (`server/sim_row.hpp`) round-trips a player bit-identically for the
  `("tidepool","sim",owner,gid)` handoff row, with three planted controls (`SIM_ROW_RZ3_PASS`).
- **Transport** — the fz QUIC/WebTransport stack's crypto is aligned to OpenSSL (FDB's own library), gated
  deterministic under the simulator (`628bee4017`); the tidepool WebTransport wiring is still open (below).
- **Unshipped for the lift** — the dead prow-union path in the FDB layer (`4a2df3f1d8`), the lifted
  `layers/use` (the cua desktop SDK) and `layers/hidama` subrepos (`6172073f94`; their content lives upstream
  at `V-Sekai-fire/interactor-cua-driver` and `V-Sekai-fire/hidama-netphysd`), and the transitional ws-to-UDP
  browser-gate scaffold (`serve.py`/`browser_gate.py`/`run_gates.sh`/`run_fdb_gate.sh`, `d030cb49b8`).

## Open backlog

- [ ] **Sub-island stage, RZ.3 — handoff.** A player's authority migrates across copies as its key crosses a
  range boundary, while its session and outbound port stay pinned to its connect copy (the session/authority
  split + input queue). The sim-row codec has landed (Settled); a bot-specific server path is blocklisted, so
  that sim-row is the only non-session route. **Remaining**: the atomic Morton key-move under the owner lease,
  the session-here/authority-remote and authority-here/no-session slot split, and the input queue. The sim-row
  is written **lazily** — only in the handoff transaction, never every tick — so it does not double each
  player's per-tick mutations against the ~1,000–1,200/commit budget. → the critical-path next step. `[design]`
- [ ] The process model past instanceable copies, and when `tidecaller/` and `vsekaiCommons/` drain to empty.
  **Blocked on the process-model decision** (where the composition root lives once copies instance). `[design]`
- [ ] **The second port: client-facing HTTP/3 (QUIC)/WebTransport.** Raw UDP is the only transport now — the
  ws-to-UDP bridge was unshipped (Settled), so the browser has no transport until this port lands. The fz QUIC
  crypto is aligned to OpenSSL and gated (Settled); **remaining**: the tidepool WebTransport wiring — server
  connection demultiplexer, the reliable/unreliable datagram lanes, and the browser (`web/app.js`, still
  speaking WebSocket) and bot clients. A later phase out of the current authority work. `[design]`
- [ ] **The recovery freeze is masked, demonstrated.** The client dead-reckons from the packet `vel`/`accel`
  across the ~3–4 s transaction-system recovery, so a player sees motion rather than a hard freeze, and the
  server reconciles on resume. **Blocked on a client-prediction build** (the browser avatar does not dead-
  reckon today; a change in `web/app.js`). → build the prediction, then a gate that kills an `fdbserver` mid-
  playthrough and asserts the client keeps moving within tolerance; control: prediction off → freeze visible.
  `[design]`
- [ ] **Unlock write-throughput scaling by cores.** The ~1,000 commits/s wall is the gate cluster's *minimal*
  transaction system (`configure new triple ssd-rocksdb-v1` with no role counts recruits one commit proxy, one
  resolver, one TLog on one storage shard), so client cores cannot help. The unlock (decided **roles + storage
  shards**) is FDB's own horizontal scaling: more commit proxies/resolvers/TLogs, split the Morton keyspace
  across more storage shards/teams, each role a single-threaded `fdbserver` `taskset`-pinned to a physical core
  (8-core box: pin the commit-pipeline roles and storage, singletons share, clients float). The core-pinned
  `web/fdb_up_scaled.sh` harness and the owner-partitioned `tide_mako` cell-guard range have landed
  (`a2d0da93b3`). **Remaining**: stand it up, confirm the `("tidepool",…)` range spans multiple shards, re-run
  `run_isolated_cores_sweep.sh` to show entity-updates/s rises with cores (vs the flat ~52k), then run the
  tide-client player ramp against the scaled cluster for the **players-held count under the marks** — the
  score. `[design]`
- [ ] **RelEngine as a migration layer — relational-logic migration for every persisted-schema change**
  (standing requirement). Any change to a persisted keyspace schema (`ent`/`sim`/`build`/`input` row layout or
  a `VERSION` bump) ships a migration in the relational-logic language, realized as **RelEngine as a layer**:
  lift the fork's deterministic Datalog engine (`fdbserver/workloads/RelEngine.{h,cpp}`, rules-as-data, bit-
  identical under Sim2) into `layers/relengine/` (NativeAPI, keyspace-only, agrees by spec not `#include`). A
  schema change then carries the new spec + `VERSION` bump, a migration ruleset stored as RelEngine data
  deriving new-schema facts from old, and a golden test (old-corpus → migrate → bit-identical new-corpus) with
  a planted control, gated so a bumped version without a ruleset fails. Crux: RelEngine's binary EDB facts vs
  tidepool's wide tuple rows (an adapter, or a widened arity). First exercising migration: add a `VERSION` byte
  to the `ent`/fabric row (it has none; `server/fabric.hpp`) as v0 → v1. Not triggered by the core-scaling item
  (config + ephemeral only). `[design]`

## Where unknown unknowns hide

Surprises are most likely on surfaces the current setup cannot show.

- Simulation versus a real cluster. Sim2 models commit latency rather than paying it in wall-clock time; a real cluster pays real latency, fsync, and recovery. Running against a real `fdbserver`, even a one-box memory cluster, is the first check that reveals them.
- One box versus many machines. A loopback cluster cannot show cross-node latency, coordinator failover, or network partitions; those appear only on more than one machine.
- A short gate versus a soak. Twenty seconds hides storage garbage collection, data-distribution movement, and slow memory growth.
- Median versus tail, and happy path versus failure. Averages look healthy up to the knee; the deliberately hostile run surfaces the tail and the recovery stall.
- Light load versus saturation. The one measured island is unsaturated, so behavior near the knee is unknown until the sweep drives the cluster there.
