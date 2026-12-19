# RESUME — datasource-commons (island → client WebTransport feed gate)

**Parked:** 2026-12-19 · **Repo:** `V-Sekai-fire/datasource-foundationdb-layers` (the fork), lives on the
drive at `/mnt/fire/datasource-commons`, pushed to `origin/main` (last pushed main: `50055fcb0f`).
**Working branch:** `feat/netphys-idempotent-followups` (HEAD `bde77b4ae0`, 1 commit ahead of `origin/main`,
plus this session's park commits). Start here.

This park continues, on a different thread, the one in
`5-repository/bundles/datasource-foundationdb-layers-parked-20261216/` (the `layers/` → FDB-keyspace
re-architecture, Slice 1). That park's `nix-cache/` holds the costly `fdbserver`/`fdbcli` runtime closure —
reuse it to avoid a cold rebuild (see "What it needs").

## Where each part stands

- **Island-authority FDB role — Level 1 DONE and merged (#163).** A real recruited role
  (`fdbserver/islandauthority/`, `Role::ISLAND_AUTHORITY`, recruited as a singleton in
  `fdbserver/worker.cpp` / cluster controller, broadcast in `ServerDBInfo.islandAuthority`). Level 1 is
  **guest-free**: one process holds one island (zone 0), claims its lease, and commits an empty epoch-fenced
  tick each cadence (`NetphysLease.h` `leaseCommitStaged` CASes `authKey(LEASE_STATE_TAG,zone,0)`).
  - **Level 2 (resident physics world) — NOT STARTED.** `beginResidentWorld` + `stepWorldTick` over the
    content-addressed guest ELF; load-bearing for DB stability (see memory
    `datasource-commons-resident-set-db-stability`), and has **never run under the Sim2 simulator**, so it is
    added one attribute at a time. Beyond that: N-process horizontal scale (disjoint zones competing on the
    lease — needs a `ProcessClass` + CC recruiting a set, neither exists yet), the ghost/shadow replica, and
    the fz_quic edge — all of which today live only in standalone `netphysd`, not as recruited roles.

- **This session's thread — the island → client WebTransport FEED GATE. HALTED before first run.**
  - **Owner decision (binding):** pursue the **Commons-native islands-over-WebTransport loop**, NOT the
    WS/tidepool bridge path. The browser WebTransport client is cross-repo (`hidama-cube-sandbox` /
    hidama-fdb `net/transport.mjs`) and cannot be verified in a headless env, so the chosen increment is the
    **headless end-to-end gate**: a live `netphysd` + a live `netphys_loadclient`, proving the EntityPacket
    STATE feed reaches a connected WebTransport client. CI today only boot-tests `netphysd` alone and
    self-tests the client against a loopback stub — **the two are never run together**, so the loop is
    unproven. That gap is exactly what the gate fills.
  - `fdbserver/netphys/run_feed_gate.sh` — **written, syntax-clean (`bash -n`), NOT yet run end to end.**
    Single-node FDB → `seed` (guest ELF + 16-cube world + REBAC) → `netphysd` on `:7443` (MTLS=0) →
    `netphys_loadclient run` as granted player 101, asserting
    `grabs_committed>0 && held_entities>0 && held_feed_hz_mean>0`; planted control = **ungranted player
    1000**, which must fail the same assertion.

- **ws_bridge static-serving WIP — parked on branch `wip/ws-bridge-static-serving`.** The abandoned WS path
  (serve `game/web/` on the bridge's listener + bug fixes). **Do not resume unless the WS/tidepool path is
  revived.** It still carries two known bugs (below).

## Owner rulings made during the work (bind the next person)

- **Do 2D math in 3D, the way Godot does it.** The 3D fabric (micrometres, Godot frame: Y-up,
  right-handed, −Z forward) is the source of truth; a 2D client render is a *projection*, never a parallel
  2D coordinate path.
- **Islands over WebTransport is the direction**, not the WS bridge / tidepool reference game.
- (From memory, 2026-12-18) The netphys **resident set is load-bearing for DB stability**, not optional; and
  the carve's "`libnetphys` stays Flow-free" property is **rescinded** — correctness outranks it (see memory
  `datasource-commons-netphys-flow-free-rescinded`).

## Known faults and findings

- **GRANT TRAP (would look like infra failure, is a grant mismatch).** `seed.cpp:283` grants `may_grab` to
  players **101 and 202 only**; `netphys_loadclient` defaults `--player-base 1000`. Run the gate's PASS leg
  as **player 101**; the ungranted **1000** is the control. A naive default-player run would get
  `grabs_refused>0, grabs_committed=0` and look broken.
- **`feed_datagrams` already excludes heartbeats** (`netphys_loadclient.cpp:477`, `classOwner>>24 ==
  CLASS_PROP`), so it means cube STATE arrived. The tightest whole-loop proof is the `held_*` fields (the
  bot's *own* grabbed cubes fed back): `held_entities`, `held_feed_hz_mean`.
- **Seeded cubes are gid 1..16** (`seed.cpp`: `gid = gi+1`, `CUBES=16`); loadclient grabs
  `first-gid..first-gid+entities` (1..8 with the gate's `--entities 8`) — a subset, so grabs land.
- **Cubes drop under gravity** (`seed.cpp`: `z = origin + 1.0 m`), so a `--entities 0` control would NOT zero
  the feed (falling cubes are broadcast). That is why the control is an **ungranted player**, which zeroes
  `grabs_committed`/`held_entities` cleanly, not `--entities 0`.
- **MTLS=0** (browser-facing pin-only) is the mode `run_routing_gate.sh` uses and the gate uses; the client
  pins the server leaf from the shared `--cert-dir`. mTLS (MTLS=1) was not needed.
- **CI-cost caution (advisor).** Do **not** add a cold `fdbserver` build to PR checks. Before wiring the gate
  into `.github/workflows/netphys.yml`, confirm the `fdbserver` closure is a **Cachix hit** and raise the CI
  time with the owner (they flagged CI slowness; this session already removed the `fdb-sidecar` cache-warmer
  from PR triggers — pushed to main `4c8e8cee53`). The gate is heavy (cluster + seed + 2 client runs ≈ 60–90 s)
  and may belong behind a manual/`workflow_dispatch` gate rather than every PR.
- **The ws_bridge WIP branch has two unfixed bugs** (identified, not applied): `writeFrame` never advances
  `buffer.bytes_sent` after `connection->write(&buffer)` (re-sends from offset 0, then throws
  `connection_failed`, killing the listener); and the handshake read loop needs `co_await
  connection->onReadable()` first and must treat `n==0` as continue, not close (like the `toAuthority` pump).

## What it needs (path · env var that moves it)

- Flake outputs (this repo's `flake.nix`): `.#fdbserver .#fdbcli .#seed .#avbd-guest .#netphysd
  .#netphys-loadclient`. The gate resolves them from the flake by default; override any with a path via
  `FDB_SERVER / FDB_CLI / SEED / NETPHYSD / LOADCLIENT / GUEST_ELF`. Work dir is `$1`
  (default `${CLAUDE_JOB_DIR:-/tmp}/tmp/feed-gate`; CI should pass `$RUNNER_TEMP/feed-gate`).
- **Built this session** (store paths valid while the drive's `/nix` is intact):
  `netphysd` = `/nix/store/vci5glb2xarapslwmwzxsjhivn512s8x-foundationdb-vsekai-netphysd-8.0.1`,
  `netphys-loadclient` = `/nix/store/s1i6jk4isgjac40mdws0ix2d6bh1854k-foundationdb-vsekai-netphys-loadclient-8.0.1`.
- **NOT built** (the stack build was stopped at park): `fdbserver`, `fdbcli`, `seed`, `avbd-guest`. Rebuild
  online, or prime the store from the 20261216 park's `nix-cache/` (has `fdbserver`/`fdbcli`). `fdbserver` is
  the slow cold build — this is the main offline-resume cost. **Offline nix rebuild is not proven.**

## Restore and resume

```bash
# restore: the repo is on the drive; no clone needed.
cd /mnt/fire/datasource-commons
git switch feat/netphys-idempotent-followups

# resume: build the stack (online, or prime /nix from the 20261216 park nix-cache first), then run the gate.
export NIX_CONFIG="experimental-features = nix-command flakes"
nix build .#fdbserver .#fdbcli .#seed .#avbd-guest .#netphysd .#netphys-loadclient
bash fdbserver/netphys/run_feed_gate.sh
#   expect: FEED_GATE_PASS, and the CONTROL run (player 1000) printing grabs_committed:0.
#   if grabs time out: check netphysd owns the zone (grep node out for the claim/serving line) and that
#   the loadclient readiness/warmup fits RUN_SECONDS; if grabs are refused with player 101, re-check the
#   seed REBAC grants landed (the grant trap above).
```

After it is green locally, and only after confirming the `fdbserver` closure is a Cachix hit and clearing
the CI-time cost with the owner, wire it into `.github/workflows/netphys.yml` (likely behind
`workflow_dispatch`, not every PR). Then record a frontier-learning iteration and, in `BURNDOWN.md`, note
the island→client WebTransport loop is now gated end to end.
