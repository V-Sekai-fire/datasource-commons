# A3 — tidepool-fire: 22,000 bots on a FoundationDB layer

**Owner:** iFire · **Planned:** 2026-12-15 · **Deadline:** 2026-12-26 · **Format:** A3 one-pager

## 1. Background

The MMO server challenge (`arjaythedev/mmo-server-challenge`, rules vendored in
[`rules/`](rules/)) runs one experiment: how many players can a server hold? We build our own entry,
Tidepool, as a **FoundationDB layer**, and try to win our own challenge (competition Phase 1). This is
the second attempt; the first (`garrison-sandbox-fire`) stopped at 9,000.

## 2. Current condition (observed)

- **Measured 2026-12-15 (bpf, build stopped, load < 2): the referee, not the server, is the
  bottleneck.** Clean boundary — **1,000 bots PASS, 1,500 FAIL**. At 1,500 the single-threaded
  **referee (our `tidepool_bot`) is pegged (0.98 core)** while the **server holds a perfectly punctual
  20 Hz tick at 0.26 core** (0.33 at 2,000), with **zero UDP drops**. The blocker is the measurement
  harness, not the server.
- Two earlier claims **retracted** (see §4): the "> 1,400 B datagram violation" and the "single-process
  server ceiling ≈ 1–2k".
- Prior attempt (`garrison-sandbox-fire`) held **9,000**; 9,500 marginal. FoundationDB was **not** the
  limit (FDB phase ~0.2 ms/tick); **simulation** 19.8 ms and **fanout** 19.1 ms grew faster than linear.
- Leaders' techniques listed but **not built**; RFD66606-6010 (layer-by-processes) conformant at 2
  processes, spikes **not run**.

## 3. Target

Hold **22,000 bots for 5 minutes** on one AWS `c6in.2xlarge` (8 vCPU, 16 GB), with Tidepool's own game
and client. Reference point (leader, Hell Casino): 22,000 at ~**6.4 µs CPU per delivered player-tick**
and ~**64.5 KB/player/s**; near 21,500 the NIC, not the CPU, is the limit. Jitter p99 well under 100 ms.

## 4. Analysis

**The prior 9,000 ceiling** was per-tick CPU (simulation + fanout super-linear in one process without the
leaders' encode/pack/send techniques), not FDB. **Today's blocker is different and measured: the referee
itself.** `evaluateTick` is O(bots × seen-records) per tick with map lookups, and ~90 % of the bot's CPU
is userspace (its `recvfrom` calls _fell_ 18.1M→1.4M as bots rose while CPU climbed — so it is **not** the
socket/poll path). The per-tick evaluation block crosses the 50 ms tick period near 1,000–1,500 bots;
because the bot reads the clock once per block it manufactures 32–64 ms of **fake** jitter/latency that
trips the timing gates (mechanism inferred, not yet confirmed by a plaintext verdict line).

**Retractions (plainly):** (a) there is **no** > 1,400 B datagram-size violation — the server segments to
1,400 via `UDP_SEGMENT`/GSO; the large `udp_sendmsg` sizes were GSO superframes. (b) "single-process
server ceiling ≈ 1–2k" was the **load generator's** ceiling; the server's true ceiling is **unknown and
above 2,000** (it loafs at 0.33 core). FDB is still not the limit (~0.2 ms/tick).

## 5. Countermeasures (decisions, iFire 2026-12-15)

- **Load generator (the current blocker):** rewrite the bot in Flow as the server's epoll-under-a-
  coroutine shape, **single-threaded — multithreading is blocklisted**; scale it by one bot **process per
  core** (process-per-core), sharding the bots and ANDing the verdicts. _Caveat:_ sharding weakens
  cross-shard visibility coverage. Also make the per-record evaluation path cheaper. Only then can the
  server's real ceiling be measured.
- **Game/client:** Tidepool's gameplay, web client, `data/` and terrain map, unchanged.
- **Shape (RFD66606-6010):** one single-threaded Flow process per core, each its own FDB client, sharing
  the world only through FDB. No thread pool. `SO_REUSEPORT` input; any process sends to any client; a
  density-weighted Morton-cell partition decides whose viewers a process builds (its cells + a proved
  160-unit halo). The **router/sim split** (sim = tick, router = per-player AOI fanout, "reduce router's
  simout as low as possible") is the 22,000 architecture but **not** the current blocker — the server has
  headroom.
- **FDB knobs (for the sim-commit / router-read path at scale):** `COMMIT_TRANSACTION_BATCH_INTERVAL_MAX`
  20 ms → ~2–5 ms; the router read uses `USE_GRV_CACHE` + `CAUSAL_READ_RISKY` to skip the GRV and
  tlog-confirm round-trips. RocksDB knobs are N/A (memory/ssd engine).
- **Language:** game logic is Trust-Lean MicroC (proved in Lean, printed to C) where it fits; Flow C++20
  coroutines are the glue (tick, FDB, sockets). **No Rust.**
- **FDB/frames (RFD66606-6003/6009):** a frame shows committed state only; the tick never waits on FDB —
  a commit gets 40 ms and ≤5 attempts; a late commit's frames are dropped and the next tick's absolute
  rows supersede them.
- **Tooling:** FoundationDB-adjacent only — this repo's flake/CMake, Flow, Sim2 workloads. No cargo.
- **Referee:** our own simulation is the only referee until the pull request; the official `tide-bot` is
  not run before that.
- **Where:** `main`, behind flags; `submissions/tidepool-fire` is filled only at PR time.

## 6. Plan (standard work: simplest working system first)

1. **Seed.** One server process playing Tidepool exactly, the per-tick commit, the web server, and the
   referee workload. _Gate:_ referee passes, GOLD holds, two runs per seed give the same `Unseed`.
2. **6010 at N processes.** Spikes 001 (synchronised start), 003 (halo reads), 004 (density partition) as
   Sim2 workloads; 002 (`SO_REUSEPORT`) on the desk. _Gate:_ referee + GOLD at N = 2, 4, 6-7.
3. **Leader techniques,** one frontier level each (8 seeds, a null lane, a planted slow lane): records
   encoded once a tick in spatial order, per-cell SIMD circle-mask bounds, enter/leave from bit diffs vs
   4 ticks ago, packing into the send buffer, `sendmmsg` of 64-128, `UDP_SEGMENT` once. Hot loops as MicroC.
4. **Ramp on the desk** (server CPUs 0-7, bots 8-15) to 22,000: ≤~6.4 µs/player-tick, ≤~65 KB/player/s,
   jitter p99 ≪ 100 ms; then a 5-minute hold.
5. **Pull request** (on iFire's word): copy into `submissions/tidepool-fire`; upstream CI + the
   maintainer's `benchmark` run judge it.

| Component                                                 | Written in                                         | Tested by                                                   |
| --------------------------------------------------------- | -------------------------------------------------- | ----------------------------------------------------------- |
| Game rules (Tidepool core + extensions)                   | MicroC, proved in Lean                             | Lean proofs + the simulation referee                        |
| Server process: tick, FDB, sockets, 6010 partition + halo | Flow                                               | Sim2 workloads (BUGGIFY, identical `Unseed`), then the desk |
| Bots + referee                                            | Flow simulation workload                           | itself, against N simulated server processes                |
| Load generator                                            | Flow program, real UDP                             | the desk ramp                                               |
| Web + WebSocket bridge (`/`, `/data/`, `/ws`)             | Flow program, wire-compatible with `crates/bridge` | a simulated HTTP test, then a browser                       |
| Web client, `data/`, terrain                              | Tidepool's, copied                                 | —                                                           |

**Layout/flags:** `fdbserver/tidepool/` (server, web, load generator, shared headers; `lean/` holds the
MicroC kernels + printed C); `fdbserver/workloads/Tidepool*.{cpp,toml}` (bots + referee). CMake option
`TIDEPOOL_FIRE`, off by default, gates every new target. **Divergence to reconcile:** the code built so
far is a _top-level_ `tidepool-fire/` against `.#fdb-runtime`, not this `fdbserver/tidepool/` layout.

**Referee checks** (what `tide-bot` checks, mirrored in simulation): tick jitter (p95 < 50 ms, p99 < 100
ms); positions exact from inputs + terrain; everyone within 150 units seen, nobody beyond 155, near every
tick, far ≥ every 4th tick; USE answered within 2 ticks, early USE → `REJECT(0x03,15)`, balances exact,
odds within 5σ; hotspot at the seeded position; datagrams ≤ 1,400 B; forbidden `LAYER` → `REJECT(0x04,16|17)`.
GOLD = every player sees every player the rules require, checked exhaustively.

## 7. Follow-up (status: seed run and measured 2026-12-15; load generator is the next build)

The seed server runs; the ramp above measured it. **Next build:** the Flow process-per-core load
generator (above) plus a plaintext per-check verdict line, then re-ramp to find the server's real ceiling.
Resume broader work when the desk is quiet (load average well under 16) or when asked.

- Build: `nix build "git+file://$PWD?rev=$(git rev-parse HEAD)#tidepool-fire"` (the rev form keeps another
  session's uncommitted edits out of `.#fdb-runtime`'s source hash) → `bin/{tidepool_server,tidepool_bot}`.
- The server is the first entry's C++ Tidepool port as one single-threaded Flow process: the thread pool
  is an inline loop, the multi-process tick (blocking sleeps) is removed, the world is in memory
  (`fdb_layer_memory.cpp`; the Flow FDB layer is next), reporting via trace events, a CounterCollection
  and latency samples.
- **Done 2026-12-15:** local referee runs on ports 7100-7115 (`HOTSPOT_SEED=42`, bot `--seed 42`),
  bpf-measured (per-thread CPU, tick punctuality, loop cadence, UDP drops, no FDB trace). Result: the
  single-threaded referee saturates its core at ~1,000-1,500 bots while the server loafs (§2, §4). The bot
  also never raised `RLIMIT_NOFILE` (fd exhaustion aborted it > ~1,000 until raised).
- **Open questions (to measure, not pick):** whether one in-memory `fdbserver` keeps up with N clients'
  per-tick commits + halo reads at 22,000, and how many cores FDB needs (6010's queuing bound); whether
  `.#fdb-runtime` substitutes from Cachix within the 10-minute `build.sh` limit on the scoring box; how
  Flow's single thread shares a tick between compute and FDB futures without growing the barrier tail
  (long compute must yield); the receive poll interval (1 ms) and catch-up limit (1 s) in `tidepool_server.cpp`.
- Fly.io: nothing deployed (the `garrison-bench` machine was stopped; its 3 GB volume remains). Production
  is to cost exactly a $12 server once there is something to serve.
