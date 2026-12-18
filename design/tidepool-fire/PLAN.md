# tidepool-fire: Tidepool on FoundationDB, a second attempt at 22,000 bots

Planned 2026-12-15. Nothing is built yet.

## Goal

Hold 22,000 bots for 5 minutes in the MMO server challenge
(`arjaythedev/mmo-server-challenge`, rules in its `docs/CORE.md`; deadline
2026-12-26) on one AWS `c6in.2xlarge` (8 vCPU, 16 GB), with the challenge's own
game and client (Tidepool) and a server that is a FoundationDB layer. The leader,
Hell Casino, holds 22,000 at about 6.4 µs of CPU a delivered player-tick and
64.5 KB a player a second; near 21,500 the NIC, not the CPU, is the limit.

## Why the first attempt stopped at 9,000

The first entry (`submissions/garrison-sandbox-fire`) held 9,000; 9,500 was
marginal. FoundationDB was not the cause: the FDB phase cost about 0.2 ms a tick.
The simulation (19.8 ms at 9,000) and the fanout (19.1 ms) grew faster than
linear, the leaders' techniques were listed but not built, and Garrison's own
gameplay added cost. The layer by processes (RFD66606-6010) was designed and
conformant at 2 processes, but its spikes were not run.

## Decisions (iFire, 2026-12-15)

- **Game and client:** Tidepool's gameplay, web client, `data/` and terrain map,
  unchanged.
- **Language:** game logic is Trust-Lean MicroC (specified and proved in Lean,
  printed to C), used wherever it fits. Flow C++20 coroutines are the glue: the
  tick, FoundationDB, sockets. No Rust.
- **Shape:** RFD66606-6010. One single-threaded Flow process a core, each its own
  FDB client, sharing the world only through FDB. No thread pool. Input by
  `SO_REUSEPORT`, any process sends to any client, a density-weighted Morton-cell
  partition decides whose viewers a process builds, and a process reads its cells
  plus a proved 160-unit halo.
- **FDB and frames:** a frame shows committed state only, and the tick never waits
  on FDB (RFD66606-6003, RFD66606-6009): a commit gets 40 ms and at most 5
  attempts; a late commit's frames are dropped, and the next tick's absolute rows
  supersede them.
- **Tooling:** everything is FoundationDB-adjacent: this repository's flake and
  CMake, Flow, Sim2 workloads. No cargo.
- **Referee:** our own simulation is the only referee until the pull request to
  the competition. The official `tide-bot` is not run before that.
- **Where:** `main` of this repository, hidden behind flags; the challenge folder
  `submissions/tidepool-fire` is filled at pull-request time.

## Components

| Component | Written in | Tested by |
| --- | --- | --- |
| Game rules (Tidepool core and extensions) | MicroC, proved in Lean | Lean proofs and the simulation referee |
| Server process: tick, FDB, sockets, 6010 partition and halo | Flow | Sim2 workloads (BUGGIFY, identical `Unseed`), then the desk |
| Bots and referee | Flow simulation workload | itself, against N simulated server processes |
| Load generator | Flow program, real UDP | the desk ramp |
| Web server and WebSocket bridge (`/`, `/data/`, `/ws`) | Flow program, wire-compatible with `crates/bridge` | a simulated HTTP test, then a browser on the desk |
| Web client, `data/`, terrain | Tidepool's, copied | - |

## Layout and flags

- `fdbserver/tidepool/`: the server process, the web server, the load generator
  and their shared headers; `fdbserver/tidepool/lean/` holds the MicroC kernels
  and the printed C.
- `fdbserver/workloads/Tidepool*.cpp` and `Tidepool*.toml`: the bots and referee
  as workloads.
- **The flag:** CMake option `TIDEPOOL_FIRE`, off by default, gates every new
  target and workload, so `main` builds and behaves as before. Flake outputs for it
  are added only behind the same flag.

## The referee checks (what `tide-bot` checks, in simulation)

Tick jitter (p95 under 50 ms, p99 under 100 ms); every position exact from inputs
and terrain; everyone within 150 units seen, nobody beyond 155, near players
every tick, far ones at least every 4th tick; USE answered within 2 ticks, early
USE rejected with `REJECT(0x03, 15)`, balances exact, odds within 5 sigma; the
hotspot at the seeded position; datagrams at most 1,400 bytes; forbidden `LAYER`
rejected with `REJECT(0x04, 16)` or `(0x04, 17)`. Also GOLD: every player sees
every player the rules say, checked exhaustively, not sampled.

## Steps, simplest working system first

1. **Seed.** One server process playing Tidepool exactly, the per-tick commit, the
   web server, and the referee workload. Gate: the referee passes, GOLD holds,
   and two runs per seed give the same `Unseed`.
2. **6010 at N processes.** Spikes 001 (synchronized start), 003 (halo reads) and
   004 (density partition) as Sim2 workloads; 002 (`SO_REUSEPORT`) on the desk.
   Gate: the referee and GOLD at N = 2, 4 and 6-7.
3. **Leader techniques,** one frontier level each (8 seeds, a null lane, a planted
   slow lane that must be caught): records encoded once a tick in spatial order,
   per-cell bounds with SIMD circle masks, enter and leave from bit diffs against
   4 ticks ago, packing straight into the send buffer, `sendmmsg` of 64-128 and
   `UDP_SEGMENT` once on the socket. Hot loops as MicroC kernels.
4. **Ramp on the desk** with the Flow load generator (server on CPUs 0-7, bots on
   8-15) to 22,000: CPU about 6.4 µs a player-tick or less, at most about 65 KB a
   player a second, jitter p99 well under 100 ms; then a 5-minute hold.
5. **Pull request** to the competition, on iFire's word: copy into
   `submissions/tidepool-fire`, then the upstream CI and the maintainer's
   `benchmark` run judge it.

## Not known

- Whether one in-memory `fdbserver` keeps up with N clients' per-tick commits and
  halo reads at 22,000, and how many cores FDB needs (6010's queuing bound).
- Whether `.#fdb-runtime` substitutes from Cachix fast enough for the 10-minute
  `build.sh` limit on the scoring box.
- How Flow's single thread shares a tick between compute and FDB futures without
  growing the barrier's tail; long compute must yield.

## Status: parked 2026-12-15

Built, never run. Resume when the desk is quiet (load average well under 16) or when asked.

- `tidepool-fire/` builds with `nix build "git+file://$PWD?rev=$(git rev-parse HEAD)#tidepool-fire"` (the rev form keeps
  another session's uncommitted edits out of `.#fdb-runtime`'s source hash; the runtime then substitutes from Cachix).
  It gives `bin/tidepool_server` and `bin/tidepool_bot`.
- The server is the first entry's C++ Tidepool port as one single-threaded Flow process: the thread pool is an inline
  loop, the multi-process tick (blocking sleeps) is removed, the world is in memory (`fdb_layer_memory.cpp`; the Flow
  FoundationDB layer is next), and it reports through trace events, a CounterCollection and latency samples.
- `tidepool_bot` is the local referee: bots over the real UDP transport checking the pass marks of `docs/CORE.md`.
  Its first run is the next step: the server on ports 7100-7115 (`HOTSPOT_SEED=42`), 200 bots for 70 s, then read
  `TidepoolBotCheck` and `TidepoolBotVerdict` in the bot's trace file. Desk units for it are written
  (`tidepool-local-server`, `tidepool-local-bot`; scripts in the checkout's `.git/fh-scratch/jobs`).
- Still to measure, not pick: the receive poll interval (1 ms) and the catch-up limit (1 s) in `tidepool_server.cpp`.
- Fly.io: nothing deployed. The `garrison-bench` machine was found running and stopped (its 3 GB volume remains);
  production is to cost exactly a 12-dollar server once there is something to serve.
