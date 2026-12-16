# The V-Sekai Commons core (v1)

**Status:** Draft · **Contributors:** K. S. Ernest (iFire) Lee; V-Sekai

**Make any game you like — as long as it is V-Sekai Commons. You compose only from this core, a closed and
complete set of primitives: rich enough for any game, with nothing outside it.**

This is a **closed-world** contract, the deliberate inverse of an open platform that hands you an extension
range to fill. The theme, art, avatars, the things people build and the social life of the place are all
yours — the creativity is unbounded in _what_ you make — but the primitives you make it from are fixed:
everything composes from this set, nothing extends it. What is fixed is a small layer underneath all of it:
one shared 3D world, players seeing each other, and one committed action that the authority decides. The
GuestRV interpreter runs that layer; everything else is a guest ELF or a piece of content on top of it. The
core **enumerates exactly what is valid; anything not listed is invalid**, and its numbers are **append-only**
— never reused or renumbered.

The **build-and-share world** in [PRD.md](PRD.md) is the reference use-case: a complete product built on the
core, with its building, co-presence and content sent on top.

## Why there's a core at all

This is my chance to build it, so the ethos is **minimize primitives, maximize use-cases**: every
mechanic composes from a small orthogonal set, never a new subsystem. A fixed core is also the only thing the
gate can judge — the gate can tell "correct" from "wrong" only where "correct" is pinned, and runs are only
comparable when every build does the same base amount of work. So the core fixes exactly the things that make
this hard — one un-split world, a moving crowd, who-sees-whom, a fair committed action, deterministic re-step
— and nothing else. The set, closed and append-only:

- **One computational IR — RISC-V** (`rv64imac`), reached through the GuestRV ECALL ABI; it evaluates the
  `logic` basis of the factored primitive below. Behaviour authored in C, in Lean4 MicroC, or as a glTF
  **`KHR_interactivity`** graph all lower to this one IR — there is no second behaviour VM.
- **One geometric IR** — an op algebra (CSG / SDF / Slug) plus **one factored primitive, `loop × keyframes ×
  basis`**, over a closed basis set ([GEOMETRY.md](GEOMETRY.md)). The **basis** picks the use-case: a temporal
  basis is motion, a geometric basis is animated or sampled geometry (point clouds and Gaussian splats are
  bases, not new primitives), and the **`logic` basis is behaviour**, run on the computational IR above. Motion
  is this primitive with a temporal basis, not a primitive of its own.
- **One content primitive** — OCI/casync content-addressing for assets, the engine image, geometry and motion
  alike.
- **The six verbs** — exactly `MOVE / USE / LAYER / SCULPT / COMMAND / TRAIN`, SCULPT central; no seventh.

Building and social presence are the use-cases; combat composes from the physics guest and the verbs, not a
bespoke system.

**The party** is the one mechanic the core itself schedules: a seeded point that converges the crowd,
moving on a fixed cadence so the hot island changes through a session. The product decides what it means — a
concert, a premiere, a build jam — but crowding it is what makes the problem hard, and the seeded path
([`core.json`](core.json) `event`) is what lets CUA converge on it and the gate stay deterministic. It is
announced as a `command` (packet class 128), not a new primitive. This is the moving crowd the concentric
halos and the migration path exist to survive ([Capacity and passing](#capacity-and-passing)).

## The world

- One shared **3D world** — orientation in `SO3`, positions in **int64 micrometre** frames (distances are
  quoted here in metres). Integer, not float: the frame holds **uniform micrometre precision across a ±61 AU
  cube**, so a hair strand resolves the same next to the origin or out past Neptune — no precision drift far
  from centre, which a float frame cannot promise. Everyone is in it at the same time.
- **Nothing localized.** Single-shard: no shards, instances or copies. Two players next to each other always
  see each other, wherever and whenever they joined. (The gate checks this, so a split world fails the
  vis-check on its own.)
- **Splitting the _work_ is fine.** Inside the authority, divide the world however you like — tiles in Morton
  order, cores owning slices, islands with their own lease. Players must not be able to tell.
- **Stateless re-step.** A running world's entire working state lives in the FDB Tuple layer, not in the
  interpreter. Each tick reads its state from FDB, advances, writes it back and commits; the VM between ticks
  is disposable. A fresh interpreter on another node continues bit-identically with no VM-memory
  serialization — which is what lets the one world live-migrate and scale across cores and nodes (see
  [The migration path](#the-migration-path)).
- **64 ticks a second.** The tick budget is **15.6 ms**, and the FDB commit dominates it ([PROTOCOL.md →
  Ticks](PROTOCOL.md#ticks)).

## Strata and layers

The world has **strata** — the layers and points of interest a player occupies, **exactly one at a time**,
starting on a default stratum on join. A stratum is whatever the product makes it (a plaza, a stage, a
workshop, a surface/dungeon pair); what being on one _means_ for mechanics is the product's business, not the
core's. The reference product maps strata to garrison's social roles and POIs.

- **No terrain grid.** There is no cell map of where a player may stand: the world is the **built, committed
  state**, so where you can go is where something has been built and which stratum it exposes. The open
  default is one stratum everywhere.
- **Switching** is the `LAYER` verb: valid when the target stratum is exposed where the player is and the
  player holds it, otherwise refused — the stratum analogue of a wall. Asking for the stratum you are already on
  is a harmless no-op.
- **Locked strata.** Some strata are locked; the product unlocks them per player — a role earned, a place
  granted — through its own content and verbs. **A core op alone never unlocks a stratum**, so a player who
  only moves, USEs and switches keeps their default strata (the closed-world line: unlock is product content,
  not a new core primitive).
- **Visibility crosses strata.** The vis-check is **world-space distance, not per-stratum**: a peer on an
  under-layer within halo 0 is seen ([What every player sees](#what-every-player-sees)). Locking a stratum
  shapes where players go; it cannot hide the crowd from the authority.
- **Membership is committed state.** Which stratum a player is on is durable tuple state, read key-ordered
  like everything else, so a re-stepped or migrated world places everyone on the same stratum bit-identically.

## What every player sees

Visibility is **concentric tile-halos**: rings of Morton tiles around the viewer, graded on two axes — update
rate and representation resolution. The innermost ring is the interactive bubble; each ring out reaches
further at a lower rate and a coarser resolution, to the edge of the frame.

- **Halo 0 — the interactive bubble.** Everyone within **50 metres** is seen at the full **64 Hz**, full
  per-entity fidelity; nobody beyond **52 metres** (a 2-metre buffer against flicker). Hair-scale detail lives
  here. This is the **vis-check** — the correctness property of a social world and the whole of the "nothing
  localized" promise.
- **Halos 1…N — reach.** Each outer ring grows by a radius factor, updates at a fraction of 64 Hz, and is
  **aggregated to a bounded representation budget** via the geometric IR — a distant crowd becomes a handful
  of impostors, a planet one coarse body ([GEOMETRY.md](GEOMETRY.md)). The outermost rings reach solar-system
  scale ([The world](#the-world)'s ±61 AU frame) with periods longer than any session, so they read as static
  scenery. The halo schedule is in [`core.json`](core.json) (`vis`).
- **Under-layer peers are included** — the check is world-space distance, not per-layer.
- **The vis-check is halo 0.** The host's area-of-interest answer for the interactive bubble must match the
  reference oracle exactly; the gate plants controls that must fail (see
  [What CUA and the gate do](#what-cua-and-the-gate-do)).

**Why concentric halos, and not one radius:** a single cutoff forces a choice between seeing your neighbours
in detail and seeing the world at all. The rings give both — full fidelity near, bounded-cost reach far —
because what each ring costs is its **representation budget**, not its radius. A shell's entity count grows as
r³, so rate falloff alone cannot pay for reach; aggregating each ring to a fixed representation count does,
and that aggregation is just the geometric IR re-evaluated at the ring's resolution — no new subsystem.

## The ECALL ABI

The guest talks to the host through a small, fixed **ECALL ABI** over the FDB Tuple layer. The byte-level op
table is in [PROTOCOL.md → The GuestRV ECALL ABI](PROTOCOL.md#the-guestrv-ecall-abi); the op numbers are in
[`core.json`](core.json) (`abi`). Here is the contract.

### The ABI is fixed; the guest logic is not

What the ops are, and what each reads or commits, is fixed — that is what keeps the host minimal and the gate
able to judge. _How_ a guest uses them is free: a guest is an ordinary `rv64imac` ELF that reads tuple keys,
decides, and commits. The host runs no game logic; it serves the ABI and nothing more.

### Guest → host

The guest sets tuple bytes (op 30), commits them under an owner-key lease (op 32), reports a result (op 1),
and exits (op 93). The commit is the only way state becomes durable, and it is guarded by the lease.

### Host → guest

The host returns tuple bytes the guest reads (op 31) and the result of a key-ordered range query. Every read
is key-ordered, so the guest sees the same bytes in the same order on every node — a precondition of
deterministic re-step.

## SCULPT: the committed action

Every world has actions whose outcome only the authority decides. **SCULPT** — build — is the one the core
fixes, and the central one of the six verbs (`MOVE / USE / LAYER / SCULPT / COMMAND / TRAIN`). When a player
SCULPTs, the authority meshes the build — a term of the geometric IR, a CSG/SDF/Slug op tree or a
`loop × keyframes × basis` expansion ([GEOMETRY.md](GEOMETRY.md)) — and **commits it to the one world under an
owner-key lease** (ABI op 32), and from that commit it is **seen by everyone** and saved. The commit is the
authority's decision and is guarded by the lease, so two nodes cannot both claim the same owner key. What a
build looks like is the product's; that it is committed, shared and durable is the core's.

Unlike a random loot roll, **SCULPT is deterministic** — the gate checks that a change replays to a
bit-identical `Unseed`, not that an outcome distribution holds — so the committed action has no weighted
outcomes table ([`core.json`](core.json) `sculpt`). A random cosmetic or marketplace pull, if there is one,
is a product-layer mechanic ([PRD.md §8](PRD.md)), never part of this core.

## The migration path

The load-bearing hard path is **live-migration by stateless re-step**, the same fence netphysd islands
migrate under. A node holds a world (or an island of it) under an owner-key lease; its durable state is in
FDB. A fresh node takes the lease, reads the committed state, and **resumes the tick bit-identically** — no
VM-resident state crosses the gap. The running acceptance: node A commits through its budget and reports
**64**; node B, a fresh interpreter, resumes A's committed state and reaches **128 = 2·BUDGET**; the planted
`NO_RESUME` control reaches 64 and fails, proving the resume is load-bearing (the numbers are in
[`core.json`](core.json) `migration`). This is the mechanism behind [The world](#the-world)'s "scale across
cores and nodes."

## What CUA and the gate do

Two judges stand in for players and for correctness.

- **CUA** (the computer-use driver) really plays the product: it replays one change end-to-end — build it,
  see it, save it — and every change ships with a **planted no-op control** that must _not_ pass, so a gate
  that always passes is caught.
- **The BUGGIFY determinism gate** runs each simulator change twice per seed, across seeds, with faults
  injected (`-b on`). It checks a **bit-identical `Unseed`** between the two same-seed runs and no `SevError`
  trace event.
- **The vis-check differential** runs the host AOI against the oracle with its own planted controls — a
  planted miss the checker fails to catch exposes a checker that sees nothing.

## Capacity and passing

There is no player-count leaderboard here; the capacity claim is a **model plus a desk measurement**. A tick
costs `step(owned) + AOI(owned × neighbours-in-halo-0) + halo-read(the concentric tile-halos) +
commit(changed owned)`. At fixed density δ and halo-0 radius r the neighbours in the bubble ≈ δ·(4/3)πr³ are
constant, so the interactive cost ≈ `owned × c(δ)`: **linear in owned entities, and linear in cores when cores
are added with world** (tile side L and density fixed) — the scrappy single-machine regime. The outer halos
add only their **bounded per-ring budget** (each aggregated to a fixed representation count, not its r³ of
entities), so reach to the ±61 AU frame edge is a bounded additive term, not a blow-up (see
[What every player sees](#what-every-player-sees)).

**Where it stops being linear**, honestly: subdividing a _fixed_ world grows the halo as a surface term
≈ 6r/L (sub-linear as tiles shrink); rising density makes c(δ) ∝ δr³ (super-linear in N); the party ([Why there's a core at all](#why-theres-a-core-at-all))
pins one tile to one core; the cross-core per-tick barrier lets the slowest core gate the rest. The levers are **big
tiles relative to r, bounded per-tile density, and a cheap per-entity cost** — the last being the one
`loop × keyframes × basis` primitive ([looped keyframes](#design-notes)), which drops a quiet entity's
per-tick work to `O(delta)`.

**Wire cost scales the same way.** An entity on the wire is a fixed **100-byte** packet
([PROTOCOL.md → The entity packet](PROTOCOL.md#the-entity-packet)), so the send cost is 100 bytes × visible
entities × rate — linear in what a viewer actually sees. The same three levers keep it down: a **quiet entity
sends nothing** (newest-tick-wins, no delta → no packet), the decoder **dead-reckons** from a few acked
snapshots so the authority sends fewer frames, and a looped keyframe is `O(delta)`. None of these change the
format; they change how often it is sent.

A change **passes** when it is **fork-free**, the two same-seed runs print a **bit-identical `Unseed`**, no
`SevError` is emitted, and the workload's own assertion holds — and the planted control run fails. The
numbers are in [`core.json`](core.json) (`gate`).

## Rules

- **Closed-world.** The core is exhaustive: an op, class, verb, content kind, geometric op or basis that is
  not listed is not valid — it is dropped, rejected, or decoded to nothing. Numbering is **append-only**:
  never reuse or renumber, only append. There is no open extension range to fill (the inverse of a platform
  that hands you `0xA0–0xFF`).
- **Nothing localized.** No shard, instance or per-player copy of the world (the vis-check enforces it).
- **Deterministic by construction.** Every FDB read is key-ordered; every container iterated is a
  `std::vector`; no `unordered_map` iteration or other seed-independent ordering. One such ordering breaks
  `Unseed` and fails the gate.
- **Every guest is content-addressed and sha-checked.** The pin is a content hash: a first-party guest pins a
  release of its source repo; player-authored logic is pinned by the **digest of the OCI/ORAS artifact** it is
  published as ([the content artifact format](PROTOCOL.md#the-content-artifact-format)). Either way the guest
  the system runs is the durable, sha-checked artifact; the drive travels, so the artifact travels with it.
- **No engine on the runtime host.** The engine runs only as guest ELFs on GuestRV; it is never a host
  process on the authority.

## The distinctive hook

Beyond raw capacity, the reason to be here is the **moat**: you **build in one shared, persistent,
un-localized world**, with your hands — the north star for feel is **flagship-grade physical interaction and
presence**, available in the VR mode. The core exists to make that hook cheap to compose and impossible to
fake (a built thing really is in the one world, really is seen by everyone). The look that carries it, and
how the product wins with it, are in [PRD.md](PRD.md).

## Design notes

- **One content primitive composes everything.** Assets, the engine image, geometry and motion are all the
  same OCI/casync content-addressed artifact — not separate stacks (see [PROTOCOL.md → The content artifact
  format](PROTOCOL.md#the-content-artifact-format)).
- **One factored primitive, geometry, motion and behaviour alike.** `loop × keyframes × basis`
  ([GEOMETRY.md](GEOMETRY.md)) is one primitive; the **basis** picks the use-case — temporal basis is motion,
  geometric basis is animated
  or sampled geometry (point clouds and Gaussian splats are bases, not new primitives), and the `logic` basis
  is behaviour (run on the one RISC-V IR). Motion is the temporal-basis case, not a primitive of its own.
- **Combat is not a subsystem.** It composes from the physics guest and the six verbs, like everything else;
  it is an optional later mode, never a bespoke system.
- **Looped keyframes are temporal casync.** A quiet entity commits nothing per tick (viewers extrapolate from
  its last keyframe); a keyframe commits only on a delta. Per-tick work goes from `O(entities)` to
  `O(delta)`, and a motion loop is a content blob on the same content face — but it ships only if its
  extrapolation satisfies the vis-check bit-exactly.

## Changelog

- **v1 (Draft)** — 2026-12-15: initial draft. Closed-world core — one computational IR (RISC-V), one
  geometric IR ([GEOMETRY.md](GEOMETRY.md)), one content primitive, the six verbs; the entity packet is the
  wire ([PROTOCOL.md](PROTOCOL.md)).
