# V-Sekai Commons: PRD (v1)

**Status:** Draft · **Contributors:** K. S. Ernest (iFire) Lee; V-Sekai

## 1. Overview

V-Sekai Commons is a social VR play-space. People build in one shared, persistent world, and share what they
make. Two pillars carry it. Building in the world comes first. Social co-presence comes second.

It runs on this repository, the V-Sekai FoundationDB 8.0 fork. The fork's additive "layers" are RISC-V guests
and engines, driven as FoundationDB workloads and as the netphysd cube authority.

Everything speaks one small, fixed core contract ([CORE.md](CORE.md)): one shared 3D world, players who see
each other (the vis-check), and one committed action, SCULPT, over the GuestRV ECALL ABI. The gate referees
that core. That is what makes a change's correctness checkable.

Everything else composes from a small, closed, complete set. The principle is to minimize primitives and
maximize use cases. No feature adds a subsystem, and nothing is left open to extend. You can build any game,
as long as it is V-Sekai Commons.

The set is short. One computational IR: RISC-V, through the ECALL ABI. One geometric IR: CSG/SDF/Slug, plus a
single `loop × keyframes × basis` primitive ([GEOMETRY.md](GEOMETRY.md)). One content primitive. And six
verbs. Building and social presence are the use cases. Combat is a later, optional mode that composes from
physics and the verbs, never a bespoke system.

§2 describes the reference use case, the build-and-share world, as a full product on the core. Nothing in it
is a rule the core imposes.

---

## 2. The product: the build-and-share world

Everything here is the product's own design on top of the core. Three things come from the core: the one
shared world ([CORE.md → The world](CORE.md#the-world)), who sees whom
([the vis-check](CORE.md#what-every-player-sees)), and SCULPT as
[the committed action](CORE.md#sculpt-the-committed-action). A VR roguelike-dungeon reference and garrison's
`DESIGN.md` supply mechanics where they serve the two pillars.

### 2.1 The world

The world is one shared 3D world, persistent and single-shard. Orientation is `SO3`. Positions are int64
micrometre, at uniform precision across a ±61 AU frame ([CORE.md → The world](CORE.md#the-world)). There is no
map file. The world is whatever has been built and committed into it. Its terrain is therefore the committed
FDB tuple state, byte-identical on every node. That state is the analogue of a shared pure terrain function,
and the reason two players standing next to each other always agree on what is there.

- Strata. The world is organised into strata, the points of interest and layers a player occupies one at a
  time ([CORE.md → Strata and layers](CORE.md#strata-and-layers)), mapped to garrison's social roles and
  points of interest. A stratum is whatever the product makes it: a plaza, a stage, a workshop, or a
  role-gated back room.
- Start state is data, not code. A zone's opening world is `scene_place` rows, read at reset and applied as
  PLACE ops into one input buffer (the netphysd scene model). A fresh or migrated world rebuilds its start
  state deterministically.
- Persistence. What a player builds (SCULPT) commits to this one world under an owner-key lease and stays.
  There is no instance, copy, or per-player shard. Visibility is concentric tile-halos around the viewer
  (§5), so the world can be arbitrarily large while a viewer still pays only for what is near.
- Locked strata open per player through the product's own verbs and content: a role earned, a place unlocked.
  A core op alone never opens one.

### 2.2 Moving and layers

The six verbs are `MOVE`, `USE`, `LAYER`, `SCULPT`, `COMMAND`, and `TRAIN`, with SCULPT (build) central:

| Verb      | What it does                                                                                                                                                                                        |
| --------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `MOVE`    | The client sends a **direction**, never a position; the authority integrates it under the tick, so a client cannot teleport itself. Speed is capped at the packet's `V_MAX` ≈ 0.5 m/tick (~32 m/s). |
| `LAYER`   | Switch the stratum you are on, where the world allows it; a locked stratum refuses until unlocked.                                                                                                  |
| `USE`     | Interact with a prop or fixture — grab, drag, press — through the physics guest.                                                                                                                    |
| `SCULPT`  | Build: commit a geometric-IR term to the one world (§2.3). The central verb.                                                                                                                        |
| `COMMAND` | A packet class-128 command (heartbeat, admin, product actions).                                                                                                                                     |
| `TRAIN`   | Product-layer progression — a role, a skill — gated by content, never by a core op alone.                                                                                                           |

- Authority movement makes position cheats impossible. MOVE carries a direction. The authority clamps the step
  to the world and to `V_MAX`, so no client outruns or teleports past the rules.
- Strata are gated layers. `LAYER` moves you between the strata the world exposes. A role- or content-locked
  stratum refuses the switch until the product unlocks it, the layer analogue of a wall.
- Teleport-to-friends brings a player to a companion's stratum and position in one authority-decided jump, the
  social shortcut across a large world.
- Spawn spread. New players enter at spread start points (from `scene_place`), not one pile, so presence
  distributes instead of stacking a single point of interest.

### 2.3 The build loop

```
SCULPT (meshing pen + logic basis) → COMMIT to the one world (op 32) → SEEN by everyone → SAVE AND SHARE (OCI/casync)
```

1. SCULPT. A player places and meshes a geometric-IR term with the meshing pen: a Godot-CSG / SDF / Slug op
   tree, or a `loop × keyframes × basis` expansion ([GEOMETRY.md](GEOMETRY.md)). Flat 3D comes first, hands-on
   in the VR mode. This is the central verb and the first mechanic after the running slice.
   - Placement is within pen or arm reach in VR, or a cursor ray on flat. The authority clamps where a piece
     may land, to the owner's stratum, not another island's.
   - The op tree is integer and quantised (int64-µm transforms), so the same build bakes bit-identically on
     every node.
   - A build may carry behaviour as well as shape. Behaviour is the `logic` basis of the same
     `loop × keyframes × basis` primitive ([GEOMETRY.md](GEOMETRY.md)): its keyframes are a guest lowered to
     the one RISC-V IR, authored as a glTF `KHR_interactivity` graph, C, or Lean4-MicroC. It is part of
     SCULPT, not a seventh verb. The host runs no game logic, only the guest the build ships.
2. Commit. The authority meshes the op tree and commits it to the one world under an owner-key lease (ABI
   op 32), the same fence netphysd islands migrate under, in the same tick
   ([`core.json`](core.json) `sculpt.confirm = same-tick`). Two nodes cannot both claim the same owner key.
   Shape and behaviour become durable only through this commit, the one op 32 a tick commits under.
3. Seen. From the commit, the build is in the shared world and in every nearby viewer's halo 0. The vis-check
   carries it (§5), with no item localized, and distant viewers see it through the outer halos at the ring's
   resolution. Behaviour is seen the same way: it runs as a guest on GuestRV, and the state it commits rides
   the same vis-check.
4. Save and share. A committed build publishes as an OCI/ORAS artifact of casync chunks
   ([PROTOCOL.md → The content artifact format](PROTOCOL.md#the-content-artifact-format)). A changed build
   re-sends only its changed chunks (SHA-512/256 dedup), and another player loads it into their own world.
   Behaviour needs no separate channel: it is a `logic`-basis term in the same op tree, so it travels in the
   same chunks. Saving is publishing the artifact. There is no separate export.

The working state is FDB tuple rows (`encodeTuple`), and the shareable form is the content artifact. The shape
vocabulary and limits are in [GEOMETRY.md](GEOMETRY.md); the ABI op and lease are in [`core.json`](core.json)
(`abi`, `sculpt`).

This loop is the free bottom of the content lifecycle (§8): anyone publishes a build for nothing. Save and
share hands others an artifact they can adapt and build on cheaply, because casync dedup makes derivation
cheap (the adaptation tier). The Like (§2.5) is how a creation earns the next, bigger production, up to the
party (§2.4).

### 2.4 The party (the swarm event)

The party turns the secondary pillar into an event: the moving crowd that breaks static island partitioning.
One party at a time pulls the population into one place. That forces a single island to hold a dense crowd and
then hand it on, the worst case the concentric halos (§5) and the migration path exist to survive. Without the
party, capacity is an abstraction. With it, the architecture has something to fail against.

- One at a time, reachable by all. The party sits in the reachable default stratum, so every player — flat or
  VR, on foot or teleported — can get there. Teleport-to-friends and the live feed (§2.5) point the way.
- It moves on a seeded schedule. A session-start seed drives `splitmix64`. Every 3840 ticks (60 s at 64 Hz),
  the point jumps a fixed world distance (`max_jump_m`) from the last, reflected into the reachable region at
  radius `radius_m` ([`core.json`](core.json) `event`). Because the schedule is fixed and seeded, three things
  hold: the CUA bot (§6) converges on it and verifies the path, the BUGGIFY gate stays bit-identical, and no
  build can pre-tune where the crowd will be.
- Announced as a command, not a new message. The party's position, radius, and next-move tick ride a
  class-128 command in the closed entity packet, as the heartbeat does. Adding it costs no new primitive
  ([PROTOCOL.md](PROTOCOL.md#classes)).
- The crowd migrates with it. When the party lands on an island and the crowd crosses that island's budget,
  the migration path hands the island off, node A to node B
  ([CORE.md → The migration path](CORE.md#the-migration-path)). The hot island changes through the session,
  rather than one core carrying the crowd forever.
- The product decides what it is: a concert, a premiere, or a build jam, the social magnet themed per product
  (tidepool's analogue is a feeding frenzy or a boss). Smaller per-stratum parties may also pop up.
- It is the top of the content lifecycle (§8). The most-Liked, demand-validated creations graduate from a
  personal build into the featured, scheduled, world-wide event everyone converges on, the top production the
  ladder exists to reach.

### 2.5 Multiplayer, client and UI

This section covers what makes the world live, and how the player sees it. Presence is the first pillar here,
and the client renders it.

- See everyone nearby. Each player is an `avatar` with `tracked_part` entities for head, hands, and hips (the
  packet's classes, [PROTOCOL.md](PROTOCOL.md#classes)), so others see where you look, point, and stand, along
  with your build and interaction state. Presence comes first, and the Valve Steam Frame is its first headset.
  Presence adds no role. The netphys authority relays each player's tracked parts to the players in halo 0 on
  its existing tick, without a commit per tick. Only an avatar's resting place commits, through
  FoundationDB's own roles, at the silent-island rate. A bot is a player: it sends tracked parts and reads its
  peers under the same vis-check, so bots carry the presence gate (§6) before any headset does. A `persona` is a
  simulated presence that is not a player, such as a guide or a performer.
- Nameplates send a name once, when a player comes into view.
- Spatial voice, local chat, and emotes fall off with world-space distance, so a conversation stays local to
  the people near you. That is the same radius the vis-check draws (halo 0, §5).
- Social roles and strata. Garrison's roles map onto strata, and a role can unlock a stratum, such as a stage
  or a back room, through the product's own content, never a core op. Teleport-to-friends closes distance
  across a large world in one authority jump.
- The live feed (global) carries builds committed, spaces opened, and party alerts, so creation is a social
  event and the crowd knows where the party is. It is a product-layer broadcast over the content face, not
  core state.
- The Like. A player gives a Like to a build, a space, or the party. It is give-only and positive-only: never
  a dislike, not currency, never spent or traded. Likes accumulate as product-layer state over the content
  face, not core state, and they are the demand signal that drives escalation up the content lifecycle (§8). A
  creation climbs the ladder only as far as its Likes carry it. Giving one rides a class-128 command, like the
  heartbeat and the party announce ([PROTOCOL.md](PROTOCOL.md#classes)), so it adds no new primitive. The feed
  and the density map surface where the Likes are landing.
- The density map. The authority sends the party's position plus a coarse player-density map, so the client
  can show where the crowds are, the dot-map shot (§7).
- The client is flat-first with a VR mode (§7). A zero-install desktop or web build is the front door, and the
  same codebase runs a high-fidelity VR mode on desktop and standalone headsets. The first headset is the Steam
  Frame, running the client natively (aarch64, OpenXR, the Mobile renderer). Avatars are user-uploaded
  VRM. Their MToon materials are the baseline, rendered through a PBR-capable cel shader (the SCSS approach,
  cel plus PBR lighting) lit by a volumetric-GI solution, with per-platform shader and performance tiers.
  Colours are validated in OKLab through a runnable checker, not by eye. The client draws the world and the
  meshing-pen build UI; the authority sends the shared state.

---

## 3. The machine and platform

|              |                                                                                                                                                                                                                                                                            |
| ------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Fork         | The V-Sekai **FoundationDB 8.0** fork: protocol `0x0FDB00B080000000`, API 800, Flow as plain C++20 coroutines. The authority is this repo's **netphysd** (Morton order, leases, zones; `fz` is the internal transport).                                                    |
| Guests       | Game-logic guests are **Lean4 MicroC** (proved in Lean, emitted to C, no Lean runtime); the physics guest is **AVBD** (`interactor-avbd-guest`, rv64gc) for interactability — grab/drag, holds, meshing-pen manipulation. The authoritative guest machine is **rv64imac**. |
| Artifacts    | Every guest ELF the system runs is a **pinned GitHub release** of its source repo, consumed sha-checked — the drive travels, so the release is the durable artifact.                                                                                                       |
| Build        | The client library builds from the nix flake (`.#libfdb_c`); `fdbserver` builds with cmake/ninja in the nix devShell. Both are long gcc-16 compiles, run as systemd oneshots.                                                                                              |
| Content edge | OCI/ORAS artifacts of casync chunks (`FdbChunkStore`), served over HTTP/3. A content edge and a cheap-VPS run are backlog, confirmed at the point of use.                                                                                                                  |
| Desk         | Work lands in the monorepo root tree, never inside `engine/` (read-only vendored Godot). Nothing the work needs lives only off the travelling `/mnt/fire` drive.                                                                                                           |

The monorepo is full-stack: `engine/` (Godot 4.8, read-only), `client/`, `guests/{avbd,lean}`,
`hidama-design/`, `tools/cua-driver`, vendored with git-subrepo; CI skips the vendored trees.

---

## 4. Protocol (the core is fixed)

The full contract is [CORE.md](CORE.md), and byte layouts are in [PROTOCOL.md](PROTOCOL.md). There are three
closed contracts. An unlisted op, class, or kind is invalid, and numbering is append-only.

- The GuestRV ECALL ABI runs between guest and host, over the FDB Tuple layer; it is the gate's contract. The
  guest stages tuple bytes (op 30), commits them under an owner-key lease (op 32), reports (op 1), and exits
  (op 93); the host returns tuple bytes (op 31) and key-ordered range queries. Keys are tuples like
  `("godot","mainloop",...)`, and `encodeTuple` fixes the bytes.
- The entity packet runs between authority and client, and between nodes, over QUIC. It is a 100-byte,
  fixed-size, all-integral envelope. The Lean source of truth is `V-Sekai-fire/contract-entity-packet`, and it
  is golden-tested there. Transport is QUIC through WebTransport (web) and picoquic (native), one wrapper,
  pin-only cert. The packet is the fixed payload format, not a hand-wavy "QUIC does framing."
- The content face carries OCI/ORAS artifacts of casync chunks (SHA-512/256) over HTTP/3: assets, the engine
  image, geometry, and motion, all on one content face.

## 5. Visibility and tick rules

- Tick rate targets 64 Hz, a 15.6 ms budget. The FDB commit dominates it, so the running rate is 20 Hz and a
  physics island measures 30 to 40 ([LOCKSTEP.md](LOCKSTEP.md)). There is one counter for the world. A tick
  commits under the owner-key lease and is never made up if late. A silent world ticks cheaply, as a
  digest-only lease renewal about once a second.
- Visibility is concentric tile-halos: rings of Morton tiles around the viewer, graded on rate and resolution.
  Halo 0 is the interactive bubble and the vis-check. Everyone within 50 metres is seen at full 64 Hz, nobody
  beyond 52 metres (2-metre hysteresis), and under-layer peers are included, by world-space distance, not
  per-layer. Outer halos reach further at lower rate, each aggregated to a bounded representation budget, out
  to the ±61 AU frame edge
  ([CORE.md → What every player sees](CORE.md#what-every-player-sees), [`core.json`](core.json) `vis`).
  Positions store as int64 micrometre, and distances are quoted in metres. The default schedule is
  `radius_factor 4`, `rate_falloff 4`:

  | Halo  | Radius      | Update rate | Representation                           |
  | ----- | ----------- | ----------- | ---------------------------------------- |
  | 0     | ≤ 50 m      | 64 Hz       | full per-entity fidelity (the vis-check) |
  | 1     | ≤ 200 m     | 16 Hz       | aggregated to a bounded impostor budget  |
  | 2     | ≤ 800 m     | 4 Hz        | coarser impostors                        |
  | _n_   | ≤ 50 m · 4ⁿ | 64 / 4ⁿ Hz  | bounded budget, coarsening outward       |
  | outer | to ±61 AU   | on-change   | static scenery                           |

- The tick cost is `step(owned) + AOI(owned × neighbours-in-halo-0) + halo-read + commit(changed owned)`. The
  bubble and the halos are what visibility costs, and the outer halos add only their bounded per-ring budget.
  See §7 and [CORE.md → Capacity and passing](CORE.md#capacity-and-passing) for where the cost stays linear and
  where it stops.
- The wire cost is a fixed 100-byte packet per visible entity per send, linear in what a viewer sees. Three
  levers hold it down without changing the format. A quiet entity sends nothing (newest-tick-wins, so no delta
  and no packet). The decoder dead-reckons from a few acked snapshots, so the authority sends fewer frames. A
  looped keyframe is `O(delta)` ([PROTOCOL.md → The entity packet](PROTOCOL.md#the-entity-packet)).
- The worst case is the party (§2.4): a crowd packed into one halo 0, the densest this cost ever gets. The
  per-ring budget is sized for it, so distant onlookers see the party through the outer halos at their
  aggregated budget, not as one packet each.

---

## 6. The gate

A change is done when it passes the gate, not when it compiles.

### CUA behaviour

CUA (the computer-use driver) replays one change to the running product end-to-end — build it, see it, save
it — driving the flat client, since CUA wears no headset. Because the party's path is seeded and deterministic
(§2.4), CUA can converge on the party and verify it stands where the seed says, the same crowd that drives the
migration measurement below. Every change ships with a planted no-op control that must not pass, so a gate
that always passes is caught.

### What the gate checks

- The vis-check differential runs the host AOI against a reference oracle (50 m enter, 52 m leave, under-layer
  peers included), modelled on tidepool-fire's exhaustive GOLD every-player-sees-every-required-player check,
  with planted controls that must fail. It also gates the motion basis: looped-keyframe extrapolation ships
  only if the vis-check passes bit-exactly.
- The BUGGIFY determinism gate runs every simulator change twice per seed, across seeds, with faults injected.
  It must be fork-free, print a bit-identical `Unseed`, emit no `SevError`, and the workload's own assertion
  must hold. This holds because every guest action routes through Sim2 (sim clock, seeded RNG, arena mmap,
  FDB-backed reads), and Godot builds single-threaded, so the single-hart interpreter is bit-deterministic
  with no cooperative scheduler yet.
- The nix devShell is the build gate; CI runs format, tidy, and netphys over the non-vendored tree.

In one view, each check and what passes it:

| Check       | Pass condition                                                                 |
| ----------- | ------------------------------------------------------------------------------ |
| Determinism | two same-seed runs print a **bit-identical `Unseed`**; fork-free               |
| No error    | no `SevError` trace event in the run                                           |
| Assertion   | the workload's own `expectReport` / `check()` holds                            |
| Vis-check   | host AOI (halo 0) matches the oracle; a planted miss is caught                 |
| Control     | the planted no-op / `NO_RESUME` control **fails** in the same run              |
| Migration   | node A reports **64**, node B resumes to **128 = 2·BUDGET**                    |
| Presence    | bots see exactly the peers the vis-check oracle gives, every tick, on 8 of 8   |
|             | seeds per level; each planted defect is found on 8 of 8                        |
| Build/CI    | nix devShell builds; format, tidy and netphys green over the non-vendored tree |

### The presence gate

Presence is judged by frontier learning. A level is a situation family with fixed attributes, and its eight
seeds are eight different situations, not repeats. For the relay: both peers inside 50 m, walking in across
50 m, walking out past 52 m, oscillating inside the hysteresis band, crossing a Morton tile edge, a peer on
another layer, a party crowd in one halo, and a teleport jump. Success is written before the run. Each level
also runs its planted defects: no hysteresis, per-layer distance, parts that never expire, a spoofed player id
accepted, and no speed limit. A level counts only once every defect is found on 8 of 8. The levels run in
order: the relay in simulation, the relay on a real network with loss and reordering, then the Frame client.
A person in the headset is the last check. That finding is its own lane and is never averaged into a rate.
Each iteration lands in the presence `CHANGELOG.md`, and a change stays only when frontier success rises.

### Running the gate

Build `fdbserver` with cmake/ninja in the nix devShell; build the guest ELF for rv64imac; run the workload
twice per seed with `-b on`, across seeds. The planted control (`-control.toml` / `NO_RESUME`) must fail in
the same run. The migration slice's acceptance is this: node A reports 64, node B resumes and reaches
128 = 2·BUDGET, and the control reaches 64 and fails. This is the party in miniature — a crowd arriving at an
island, crossing its budget, and being handed to a fresh node — reduced to the one measurement a desk can run.

---

## 7. Approach

The draw is simple: you build in one shared, persistent, un-localized world, with your hands, on an FDB
authority. Two product archetypes do well in this space, broad-reach platforms and distinctive craft, and
V-Sekai Commons combines distinctive craft with frictionless reach:

- Free, frictionless, cross-platform access. The flat client is the zero-install front door, so the draw is
  reachable without a headset or an install.
- A distinctive look that survives the front door: PBR-capable cel shading with volumetric GI, scaling per
  platform (WebGL2 on the flat and web tier, native Forward+/Vulkan on the desktop and VR tier).
- A VR mode that carries the VR-intrinsic appeal: hands-on building that only works in VR. It is never a worse
  flat game, and never the gate on access.

The authority is built as if competing, on the fork's netphysd. It holds players this way:

- One tick loop targets 64 Hz / 15.6 ms (running at 20, 30 to 40 measured), the FDB commit dominating the
  budget. Each island (zone) steps its guest, commits changed owned state under its lease, and the next island
  ticks. A late tick is not made up.
- Work is split by Morton tiles and islands, not by players. Cores own slices, and each island migrates by
  stateless re-step under its lease ([CORE.md → The migration path](CORE.md#the-migration-path)). Players
  cannot tell the world is split.
- Concentric-halo fan-out. A viewer's updates follow the halo schedule (§5): halo 0 full-rate, outer halos
  aggregated to a bounded budget. The send is the 100-byte entity packet, encoded once per entity per tick and
  fanned to its viewers.
- Two-path QUIC transport (WebTransport web, picoquic native), pin-only cert. The packet is the fixed payload
  ([PROTOCOL.md](PROTOCOL.md)).
- Content off the tick path. Assets, geometry, and motion are casync-chunked OCI artifacts over HTTP/3,
  deduped by SHA-512/256, never streamed through the commit.

Bandwidth is a model, not a swarm number. Per viewer, the wire cost is `100 bytes × Σ(halo entities × halo
rate)`. Halo 0 dominates (full-rate within 50 m), and each outer halo adds its bounded budget at a falling
rate. The levers that hold it down — quiet entities send nothing, dead-reckoning cuts frames, looped keyframes
are `O(delta)` — are in [CORE.md → Capacity and passing](CORE.md#capacity-and-passing). The party (§2.4) is
the stress case this must survive, and the density map (§2.5) draws the dot-map shot.

Here is what is measured, stated plainly. There is no live cloud run and no player-count leaderboard. The
capacity claim is the per-core model (§5) plus one desk measurement: the migration gate at commit `7605721`,
where node A commits through its budget and reports 64, a fresh node B resumes and reaches 128 = 2·BUDGET, and
the `NO_RESUME` control fails. No player counts, throughput, or cloud results are claimed beyond that.

The Phase 1 slice plan lands the draw first: the migratable tick kernel (done), then VR presence —
seen-by-everyone and social co-presence on the existing roles, proven with bots, then on the Steam Frame — then
build-with-the-meshing-pen, save-and-share, the per-entity-cost lever, the full ECALL ABI
(`StoreTuple`, with `getRange` / `clear` on tuple keys), then the rest of the garrison loop, then an optional
native launcher. Alongside them run the CUA play-through bot (with its planted control), the web client, and the
telemetry and dot-map recorder. Each item lands only when the CUA play-through still passes and, where it touches
the simulator, is BUGGIFY-green.

### The client path

**The web client is the client.** The one being morphed onto the Commons layer is `game/web/app.js`, the
zero-install front door: it connects, joins the world, and draws what the authority sends. Every item in the
slice plan is judged by what that client can do, because it is what a player reaches without an install.

**The native client runs for the headset.** The Steam Frame client is the same Godot codebase built natively,
because presence on the Frame comes first. It adds no native-only feature: what it draws comes from the
authority and the wire, as for every client. The optional native launcher stays last in the plan.

The two clients share the authority and the wire, never the renderer. A feature that needs a native
capability waits for the web client to prove the feature first.

## 8. Positioning and sustainability

- Positioning: a distinctive product with free, frictionless access. You pay for the content cadence, not for
  the door.
- Monetization is update-based content release. Serialized drops (seasons, chapters, packs) are the payment
  event. Each release validates and funds the next, over an always-on cosmetic and UGC-marketplace layer.
- Sustainability is a content lifecycle: a risk-laddered media-mix on the one content primitive. It mirrors
  the web-novel to light-novel to manga to anime ladder: free origination, a measured demand signal, then each
  bigger production tier gated on the demand the prior tier proved. The ladder, tier by tier:

  | Tier                       | What it is here                                                                                                                         |
  | -------------------------- | --------------------------------------------------------------------------------------------------------------------------------------- |
  | **Origination** (free)     | SCULPT → COMMIT → SAVE AND SHARE: anyone publishes a content artifact for free (§2.3).                                                  |
  | **Demand signal**          | the **Like** (§2.5) — give-only, positive-only appreciation — surfaced through the feed and density map; the measure of what is wanted. |
  | **Curated release** (paid) | a well-Liked build earns a higher-fidelity production pass, sold as an update-release drop.                                             |
  | **Adaptation**             | others build on and remix the artifact — casync dedup makes derivation cheap (§2.3).                                                    |
  | **The featured event**     | the most-Liked, demand-validated creations graduate into **the party** (§2.4), the world-wide live event.                               |
  | **Merch**                  | physical figures and kits of popular avatars and builds.                                                                                |

  Each tier is gated on demand, the way the §6 slice plan is gated on the gate. A creation climbs only as far
  as the Likes carry it, so production spend always trails proven want. The recurring curated-release layer is
  the durable revenue, and origination stays free, so the door is never the paywall.

## 9. Standing constraints

- Commit, push, and attribution follow the root `AGENTS.md`: push straight to `main`; author and committer
  `K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>`; no AI attribution lines.
- Work lands in the monorepo root tree, never inside `engine/` (the read-only vendored Godot, never
  `git subrepo push` to it).
- A preflight failure under agent supervision stops for the operator.
- Nothing the work needs lives only off the travelling `/mnt/fire` drive.

## 10. Design notes and honest scope

- Honest scope. The near-term goal is one running slice the operator can watch played, and the backlog is
  multi-PR. Any capacity number is a desk measurement plus a modelled projection, not a live cloud run. VR
  presence is first. Bots carry its gate, and a person in a Steam Frame is the final check, since CUA wears no
  headset.
- Purpose-built guests now, whole engine later. Near-term guests are purpose-built `rv64imac` ELFs on the
  ECALL ABI, with no Linux userland, as the running slice is. Running the whole engine binary as a guest — its
  program arguments and filesystem in the Tuple layer too — is a future generalization, not current scope. It
  would wrap the engine as an OCI `riscv64` image over an EROFS rootfs of content-addressed FDB blocks, behind
  a deterministic Linux-syscall subset (the linuxulator design). Building, seen-by-everyone, and save-and-share
  need only the tick kernel, SCULPT, the vis-check, and the OCI/casync content primitive, all of which exist
  today.
- Scale, as two concerns kept apart. The "22,000 bots over UDP" challenge figure and the Rust-harness port
  belong to the separate `tidepool-fire` MMO-challenge entry. V-Sekai Commons owns the one-shared-world
  per-core entity-capacity model (§5), measured per-core on the desk.
- One new subsystem only. Accounts and identity (the launcher login) is the single new subsystem, kept
  minimal. The native on-ramp serves only the installed path, and the web path needs none.
- Composition over subsystems. Combat composes from the physics guest and the verbs. The content primitive
  composes assets, the engine image, and motion loops. Looped keyframes are temporal casync. The fork-wide
  FlowRV-to-GuestRV rename is housekeeping, landed opportunistically with each toml's `Unseed` recorded first.

## Changelog

- 2026-12-19: VR presence moves first, with the Valve Steam Frame as the first headset and native client.
  Presence adds no role: the netphys authority relays tracked parts in halo 0, and only an avatar's resting
  place commits through FoundationDB's roles. Bots, which are players under the vis-check, carry a new
  presence gate judged by frontier learning (§6).

- 2026-12-16: editorial pass to Apple public-documentation voice — shorter declarative sentences, active and
  confident, fewer nested asides. No content, contract, link, or number changed.
- v1 (Draft) — 2026-12-15: initial draft. The build-and-share world on the closed core; three closed wire
  contracts ([PROTOCOL.md](PROTOCOL.md)); geometry is the CSG/SDF/Slug IR ([GEOMETRY.md](GEOMETRY.md)). The
  party (the swarm event); the content lifecycle with the Like as its give-only demand signal (§2.5, §8).
