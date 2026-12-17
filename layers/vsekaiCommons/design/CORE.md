# The V-Sekai Commons core (v1)

**Status:** Draft · **Contributors:** K. S. Ernest (iFire) Lee; V-Sekai

The V-Sekai Commons core is a closed-world contract. You build any game from it: a closed and complete set of
primitives, rich enough for any game, with nothing outside it. The theme, the art, the avatars, the things
people build, and the social life of the place are all yours, so creativity is unbounded in what you make. The
primitives you make it from are fixed. Everything composes from this set, and nothing extends it.

What is fixed is a small layer underneath all of that: one shared 3D world, players seeing each other, and one
committed action that the authority decides. The GuestRV interpreter runs that layer, and everything else is a
guest ELF or a piece of content on top of it. The core enumerates exactly what is valid, so anything not listed
is invalid, and its numbers are append-only, never reused or renumbered.

The build-and-share world in [PRD.md](PRD.md) is the reference use case: a complete product built on the core,
with its building, co-presence, and content on top.

## Overview

The design minimizes primitives and maximizes use cases. Every mechanic composes from a small orthogonal set
rather than a new subsystem. A fixed core is also the only thing the gate can judge: the gate tells correct
from wrong only where correct is pinned, and runs compare only when every build does the same base amount of
work. The core therefore fixes exactly the things that make this hard — one unsplit world, a moving crowd,
who sees whom, a fair committed action, and deterministic re-step — and nothing else. The set is closed and
append-only.

- One computational IR, RISC-V (`rv64imac`), reached through the GuestRV ECALL ABI. It evaluates the `logic`
  basis of the factored primitive below. Behaviour authored in C, in Lean4 MicroC, or as a glTF
  `KHR_interactivity` graph all lower to this one IR, and there is no second behaviour VM.
- One geometric IR: an op algebra (CSG, SDF, Slug) plus one factored primitive, `loop × keyframes × basis`,
  over a closed basis set ([GEOMETRY.md](GEOMETRY.md)). The basis picks the use case. A temporal basis is
  motion, a geometric basis is animated or sampled geometry (point clouds and Gaussian splats are bases, not
  new primitives), and the `logic` basis is behaviour, run on the computational IR above. Motion is this
  primitive with a temporal basis, not a primitive of its own.
- One content primitive: OCI/casync content-addressing for assets, the engine image, geometry, and motion
  alike.
- The six verbs: exactly `MOVE`, `USE`, `LAYER`, `SCULPT`, `COMMAND`, and `TRAIN`, with SCULPT central and no
  seventh.

Building and social presence are the use cases. Combat composes from the physics guest and the verbs, not a
bespoke system.

The party is the one mechanic the core itself schedules: a seeded point that converges the crowd, moving on a
fixed cadence so the hot island changes through a session. The product decides what it means — a concert, a
premiere, or a build jam — but crowding it is what makes the problem hard, and the seeded path
([`core.json`](core.json) `event`) is what lets CUA converge on it and the gate stay deterministic. It is
announced as a `command` (packet class 128), not a new primitive. This is the moving crowd that the concentric
halos and the migration path exist to survive ([Capacity and passing](#capacity-and-passing)).

## The world

- One shared 3D world. Orientation is `SO3`, and positions are int64 micrometre (distances are quoted here in
  metres). The frame is integer, not float, so it holds uniform micrometre precision across a ±61 AU cube: a
  hair strand resolves the same next to the origin or out past Neptune. A float frame cannot promise that,
  because it drifts far from centre. Everyone is in the world at the same time.
- Nothing is localized. The world is single-shard, with no shards, instances, or copies. Two players next to
  each other always see each other, wherever and whenever they joined. The gate checks this, so a split world
  fails the vis-check on its own.
- Splitting the work is allowed. Inside the authority, the world divides however you like — tiles in Morton
  order, cores owning slices, islands with their own lease — as long as players cannot tell.
- Re-step is stateless. A running world's entire working state lives in the FDB Tuple layer, not in the
  interpreter. Each tick reads its state from FDB, advances, writes it back, and commits, so the VM between
  ticks is disposable. A fresh interpreter on another node continues bit-identically with no VM-memory
  serialization, which is what lets the one world live-migrate and scale across cores and nodes (see
  [The migration path](#the-migration-path)).
- The world targets 64 ticks a second, a 15.6 ms budget. The FDB commit dominates that budget, so the running
  reference rate is 20 ticks a second (the server's `data/core.json`) and a physics island measures 30 to 40;
  64 Hz is the target the commit-latency work aims at, and [`core.json`](core.json) here holds that target
  ([PROTOCOL.md → Ticks](PROTOCOL.md#ticks), [LOCKSTEP.md](LOCKSTEP.md)).

## Strata and layers

The world has strata: the layers and points of interest a player occupies, exactly one at a time, starting on
a default stratum on join. A stratum is whatever the product makes it — a plaza, a stage, a workshop, or a
surface/dungeon pair — and what being on one means for mechanics is the product's business, not the core's.
The reference product maps strata to garrison's social roles and points of interest.

- There is no terrain grid. No cell map says where a player may stand. The world is the built, committed
  state, so where you can go is where something has been built and which stratum it exposes. The open default
  is one stratum everywhere.
- Switching is the `LAYER` verb. It is valid when the target stratum is exposed where the player is and the
  player holds it, and refused otherwise — the stratum analogue of a wall. Asking for the stratum you are
  already on is a harmless no-op.
- Some strata are locked. The product unlocks them per player — a role earned, a place granted — through its
  own content and verbs. A core op alone never unlocks a stratum, so a player who only moves, USEs, and
  switches keeps their default strata. This is the closed-world line: unlock is product content, not a new
  core primitive.
- Visibility crosses strata. The vis-check is world-space distance, not per-stratum, so a peer on an
  under-layer within halo 0 is seen ([What every player sees](#what-every-player-sees)). Locking a stratum
  shapes where players go; it cannot hide the crowd from the authority.
- Membership is committed state. Which stratum a player is on is durable tuple state, read key-ordered like
  everything else, so a re-stepped or migrated world places everyone on the same stratum bit-identically.

## What every player sees

Visibility is concentric tile-halos: rings of Morton tiles around the viewer, graded on two axes, update rate
and representation resolution. The innermost ring is the interactive bubble. Each ring out reaches further at
a lower rate and a coarser resolution, to the edge of the frame.

- Halo 0 is the interactive bubble. Everyone within 50 metres is seen at the full 64 Hz and full per-entity
  fidelity, and nobody beyond 52 metres (a 2-metre buffer against flicker). Hair-scale detail lives here. This
  is the vis-check, the correctness property of a social world and the whole of the "nothing localized"
  promise.
- Halos 1 through N are reach. Each outer ring grows by a radius factor, updates at a fraction of 64 Hz, and
  is aggregated to a bounded representation budget through the geometric IR, so a distant crowd becomes a
  handful of impostors and a planet one coarse body ([GEOMETRY.md](GEOMETRY.md)). The outermost rings reach
  solar-system scale (the ±61 AU frame of [The world](#the-world)) with periods longer than any session, so
  they read as static scenery. The halo schedule is in [`core.json`](core.json) (`vis`).
- Under-layer peers are included, because the check is world-space distance, not per-layer.
- The vis-check is halo 0. The host's area-of-interest answer for the interactive bubble must match the
  reference oracle exactly, and the gate plants controls that must fail (see
  [What CUA and the gate do](#what-cua-and-the-gate-do)).

Concentric halos, rather than one radius, exist because a single cutoff forces a choice between seeing your
neighbours in detail and seeing the world at all. The rings give both — full fidelity near, bounded-cost reach
far — because what each ring costs is its representation budget, not its radius. A shell's entity count grows
as r³, so rate falloff alone cannot pay for reach; aggregating each ring to a fixed representation count does,
and that aggregation is the geometric IR re-evaluated at the ring's resolution, not a new subsystem.

## The ECALL ABI

The guest talks to the host through a small, fixed ECALL ABI over the FDB Tuple layer. The byte-level op table
is in [PROTOCOL.md → The GuestRV ECALL ABI](PROTOCOL.md#the-guestrv-ecall-abi), and the op numbers are in
[`core.json`](core.json) (`abi`). The contract follows.

### The ABI is fixed; the guest logic is not

What the ops are, and what each reads or commits, is fixed. That is what keeps the host minimal and the gate
able to judge. How a guest uses them is free: a guest is an ordinary `rv64imac` ELF that reads tuple keys,
decides, and commits. The host runs no game logic; it serves the ABI and nothing more.

### Guest → host

The guest sets tuple bytes (op 30), commits them under an owner-key lease (op 32), reports a result (op 1),
and exits (op 93). The commit is the only way state becomes durable, and the lease guards it.

### Host → guest

The host returns tuple bytes the guest reads (op 31) and the result of a key-ordered range query. Every read
is key-ordered, so the guest sees the same bytes in the same order on every node, a precondition of
deterministic re-step.

## SCULPT: the committed action

Every world has actions whose outcome only the authority decides. SCULPT, meaning build, is the one the core
fixes, and the central of the six verbs (`MOVE`, `USE`, `LAYER`, `SCULPT`, `COMMAND`, `TRAIN`). When a player
SCULPTs, the authority meshes the build: a term of the geometric IR, a CSG/SDF/Slug op tree or a
`loop × keyframes × basis` expansion ([GEOMETRY.md](GEOMETRY.md)). It commits that to the one world under an
owner-key lease (ABI op 32), and from the commit the build is seen by everyone and saved. The commit is the
authority's decision, and the lease guards it, so two nodes cannot both claim the same owner key. What a build
looks like is the product's; that it is committed, shared, and durable is the core's.

SCULPT is deterministic, unlike a random loot roll. The gate checks that a change replays to a bit-identical
`Unseed`, not that an outcome distribution holds, so the committed action has no weighted outcomes table
([`core.json`](core.json) `sculpt`). A random cosmetic or marketplace pull, if there is one, is a product-layer
mechanic ([PRD.md §8](PRD.md)), never part of this core.

## The migration path

The load-bearing hard path is live-migration by stateless re-step, the same fence netphysd islands migrate
under. A node holds a world, or an island of it, under an owner-key lease, and its durable state is in FDB. A
fresh node takes the lease, reads the committed state, and resumes the tick bit-identically, with no
VM-resident state crossing the gap. The running acceptance test is this: node A commits through its budget and
reports 64; node B, a fresh interpreter, resumes A's committed state and reaches 128 = 2·BUDGET; and the
planted `NO_RESUME` control reaches 64 and fails, which proves the resume is load-bearing. The numbers are in
[`core.json`](core.json) (`migration`). This is the mechanism behind the "scale across cores and nodes" of
[The world](#the-world).

## What CUA and the gate do

Two judges stand in for players and for correctness.

- CUA, the computer-use driver, really plays the product. It replays one change end-to-end — build it, see
  it, save it — and every change ships with a planted no-op control that must not pass, so a gate that always
  passes is caught.
- The BUGGIFY determinism gate runs each simulator change twice per seed, across seeds, with faults injected
  (`-b on`). It checks for a bit-identical `Unseed` between the two same-seed runs and for no `SevError` trace
  event.
- The vis-check differential runs the host AOI against the oracle with its own planted controls, so a planted
  miss the checker fails to catch exposes a checker that sees nothing.

## Capacity and passing

The competition scores a concurrent-player ramp: the highest player count that holds for five minutes under
the pass-marks at 20 ticks/s: tick jitter p95 < 50 ms and p99 < 100 ms; input latency (MOVE → ack, USE →
RESULT) p95 < 100 ms and p99 < 150 ms; ≥ 99% connected, missed + dropped < 0.5%, and ≥ 99.9% of HELLOs welcomed
within 2 s; ≥ 99.9% of vis-checks passed and ≤ 0.01% of records beyond 155.5 units; ≤ 0.2% of rules wrong; and
≤ 100 KB or ≤ 100 datagrams per player per second. The capacity claim meets it
as a model plus a desk measurement, not a brute leaderboard run — a player is one owned entity, so the per-tick
cost here is a player-capacity model that predicts where the ramp caps. A tick costs
`step(owned) + AOI(owned × neighbours-in-halo-0) + halo-read(the concentric tile-halos) + commit(changed
owned)`. At fixed density δ and halo-0 radius r, the neighbours in the bubble ≈ δ·(4/3)πr³ are constant, so the
interactive cost ≈ `owned × c(δ)`. That is linear in owned entities, and linear in cores when cores are added
with world (tile side L and density fixed): the single-machine regime. The outer halos add only their bounded
per-ring budget, each aggregated to a fixed representation count, not its r³ of entities. Reach to the ±61 AU
frame edge is therefore a bounded additive term, not a blow-up (see
[What every player sees](#what-every-player-sees)).

The cost stops being linear in a few places. Subdividing a fixed world grows the halo as a surface term
≈ 6r/L (sub-linear as tiles shrink); rising density makes c(δ) ∝ δr³ (super-linear in N); the party
([Overview](#overview)) pins one tile to one core; and the cross-core per-tick barrier lets the slowest core
gate the rest. The levers are big tiles relative to r, bounded per-tile density, and a cheap per-entity cost,
the last being the one `loop × keyframes × basis` primitive ([looped keyframes](#design-notes)), which drops a
quiet entity's per-tick work to `O(delta)`.

Wire cost scales the same way. An entity on the wire is a fixed 100-byte packet
([PROTOCOL.md → The entity packet](PROTOCOL.md#the-entity-packet)), so the send cost is 100 bytes × visible
entities × rate, linear in what a viewer actually sees. The same three levers keep it down: a quiet entity
sends nothing (newest-tick-wins, so no delta means no packet), the decoder dead-reckons from a few acked
snapshots so the authority sends fewer frames, and a looped keyframe is `O(delta)`. None of these change the
format; they change how often it is sent.

A change passes when it is fork-free, the two same-seed runs print a bit-identical `Unseed`, no `SevError` is
emitted, and the workload's own assertion holds, and when the planted control run fails. The numbers are in
[`core.json`](core.json) (`gate`).

## Rules

- Closed-world. The core is exhaustive: an op, class, verb, content kind, geometric op, or basis that is not
  listed is not valid, and is dropped, rejected, or decoded to nothing. Numbering is append-only, never reused
  or renumbered, only appended. There is no open extension range to fill, the inverse of a platform that hands
  you `0xA0–0xFF`.
- Nothing localized. There is no shard, instance, or per-player copy of the world, and the vis-check enforces
  it.
- Deterministic by construction. Every FDB read is key-ordered, every container iterated is a `std::vector`,
  and there is no `unordered_map` iteration or other seed-independent ordering. One such ordering breaks
  `Unseed` and fails the gate.
- Every guest is content-addressed and sha-checked. The pin is a content hash: a first-party guest pins a
  release of its source repo, and player-authored logic is pinned by its content digest, a blob carried in
  the `build` or `motion` artifact it ships with
  ([the content artifact format](PROTOCOL.md#the-content-artifact-format)). Either way, the guest the system
  runs is the durable, sha-checked artifact, and because the drive travels, the artifact travels with it.
- No engine on the runtime host. The engine runs only as guest ELFs on GuestRV, never as a host process on the
  authority.

## Building in one shared world

Beyond raw capacity, the reason to build here is that you build in one shared, persistent, un-localized world
with your hands. The target for feel is high-fidelity physical interaction and presence, available in the VR
mode. The core exists to make that cheap to compose and hard to fake: a built thing really is in the one
world, and really is seen by everyone. The look that carries it, and how the product uses it, are in
[PRD.md](PRD.md).

## Design notes

- One content primitive composes everything. Assets, the engine image, geometry, and motion are all the same
  OCI/casync content-addressed artifact, not separate stacks (see
  [PROTOCOL.md → The content artifact format](PROTOCOL.md#the-content-artifact-format)).
- One factored primitive covers geometry, motion, and behaviour alike. `loop × keyframes × basis`
  ([GEOMETRY.md](GEOMETRY.md)) is one primitive. The basis picks the use case: a temporal basis is motion, a
  geometric basis is animated or sampled geometry (point clouds and Gaussian splats are bases, not new
  primitives), and the `logic` basis is behaviour, run on the one RISC-V IR. Motion is the temporal-basis
  case, not a primitive of its own.
- Combat is not a subsystem. It composes from the physics guest and the six verbs, like everything else, and
  is an optional later mode rather than a bespoke system.
- Looped keyframes are temporal casync. A quiet entity commits nothing per tick, because viewers extrapolate
  from its last keyframe, and a keyframe commits only on a delta. Per-tick work goes from `O(entities)` to
  `O(delta)`, and a motion loop is a content blob on the same content face, but it ships only if its
  extrapolation satisfies the vis-check bit-exactly.

## Changelog

- v1 (Draft) — 2026-12-15: initial draft. Closed-world core: one computational IR (RISC-V), one geometric IR
  ([GEOMETRY.md](GEOMETRY.md)), one content primitive, and the six verbs; the entity packet is the wire
  ([PROTOCOL.md](PROTOCOL.md)).
