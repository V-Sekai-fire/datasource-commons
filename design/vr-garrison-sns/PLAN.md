# A3 — VR Garrison SNS: a 3D VR world you build in together, on FoundationDB

**Owner:** iFire · **Planned:** 2026-12-15 · **Format:** A3 one-pager

## 1. Background

VR Garrison SNS is a **3D VR social play-space on netphysd/GuestRV where players build in one shared,
persistent world and share what they make** — built on this repo, the V-Sekai FoundationDB 8.0 fork, whose
additive "layers" are RISC-V guests and engines driven as FDB workloads and as the **netphysd** cube
authority. The design has two pillars: **in-world building** (primary) and **social co-presence**
(secondary). Pixel Dungeon VR and garrison's `DESIGN.md` supply mechanics — one world, the six verbs
MOVE/USE/LAYER/**SCULPT (build)**/COMMAND/TRAIN, social roles, POI/strata, and the visibility rule — where
they serve those pillars; combat is an optional later mode. The world is internally 3D (SO3, int64-µm
frames); the public face is HTTP to a browser. The repo is a full-stack monorepo — `engine/` (Godot 4.8,
read-only), `client/`, `guests/{avbd,lean}`, `hidama-design/`, `tools/cua-driver`, all vendored with
git-subrepo; CI skips the vendored trees.

**Design ethos (RISC-V).** One chance to build it, so **minimize primitives, maximize use-cases**: every
mechanic composes from a small orthogonal set, never a new subsystem. The set — the GuestRV ECALL ABI (a few
ops), the six garrison verbs (SCULPT central), **one content primitive** (OCI/casync content-addressing for
assets, the engine image and motion loops alike), and **one motion primitive** (looped keyframes on a basis).
Building and social presence are the use-cases; combat composes from physics and the verbs, not a bespoke
system.

## 2. Current condition

- **The first slice runs and passes its gate.** The Godot main loop runs as a GuestRV guest, live-migrated
  through the FDB Tuple layer: `godot_mainloop_guest.c` (rv64imac) advances a fixed-timestep integer-µs
  accumulator — the deterministic kernel of `MainTimerSync::advance` — reading `(tick, accumulator)` from
  the Tuple keys `("godot","mainloop",...)` at the start of each frame and committing them back under an
  owner-key lease (op 32, the same fence netphysd islands migrate under), carrying no VM-resident state
  across frames.
- **netphysd already does island live-migration** — a zone's durable state lives in FDB under a lease and a
  fresh node resumes the tick from the committed state (`NetphysLease.h`, `netphysd_main.cpp`). The guest
  applies that pattern to the engine loop.
- The acceptance holds: a fresh interpreter (node B) resumes node A's committed state and reaches
  `128 = 2*BUDGET`; the planted `NO_RESUME` control reaches 64 and fails, proving the resume is load-bearing.

## 3. Target

A **3D VR world many people share**: what a player builds with the meshing pen is committed to the **one
world — single-shard, nothing localized — and seen by everyone**, saved and shared. The enabling mechanism is
the Godot engine running **as a GuestRV guest** rather than a host process, its entire working state in the
FDB Tuple layer, so a running instance is resumable on any node from tuple data alone. That is **stateless
re-step** (the netphysd model): each tick reads its state from FDB, advances, writes it back and commits, the
VM between ticks disposable, so a fresh interpreter on another node continues bit-identically with no
VM-memory serialization — which is what lets one shared world live-migrate and scale across cores and nodes.
The capacity target is **linear per-core entity capacity at bounded density** (§4).

## 4. Analysis

Running the _whole_ engine as a guest, not only the tick kernel, needs the engine's inputs — program
arguments and filesystem — in the Tuple layer too. The shape:

- **Envelope: the OCI image/artifact format** (`architecture: riscv64`). The image config carries the
  arguments (`Cmd`/`Entrypoint`/`Env`/`WorkingDir`); blobs are content-addressed; it is buildable with
  `nix dockerTools`/buildah and inspectable with skopeo. This is the runwasi pattern — reuse the OCI
  machinery for a non-Linux execution target.
- **Rootfs: a read-only EROFS block image**, stored as fixed-size content-addressed blocks in FDB via the
  in-tree `FdbChunkStore` (`contrib/fz/src/casync/casync_fdb.h`, digest-keyed, SHA-512/256). A migrating
  node fetches only the blocks it touches, on demand.
- **ABI: a deterministic Linux riscv64 syscall subset** (the design of FreeBSD's linuxulator, not its
  kernel-backed code). The interpreter services the standard Linux syscalls, so guests are ordinary static
  riscv64 binaries, plus a small custom surface (a `/dev/fdb`-style device or a private-range syscall) for
  the Tuple-layer authority — the one thing Linux has no syscall for.
- **Determinism.** Every syscall routes through Sim2 (sim clock, seeded RNG, arena mmap, FDB-backed reads).
  Godot builds single-threaded, so the single-hart interpreter plus this syscall subset is bit-deterministic
  with no cooperative scheduler yet.

The Tuple keys reuse FDB's byte format in-guest (byte-identical to `FlowRVStore.cpp::encodeTuple`), and
op 30/31 already carry arbitrary Tuple byte keys, so a dedicated `StoreTuple` ECALL is a later nicety, not a
blocker.

**Scaling (per core, one shared world).** A tick costs `step(owned) + AOI(owned × neighbours-in-radius) +
halo-read(the AOI-width shell of neighbouring tiles) + commit(changed owned)`. At fixed density δ and AOI
radius r the neighbours in radius ≈ δ·(4/3)πr³ (3D) are constant, so cost ≈ `owned × c(δ)`: **linear in owned
entities, and linear in cores when cores are added with world** (tile side L and density fixed) — the scrappy
single-machine regime. Where it stops being linear, say so: subdividing a _fixed_ world grows the halo as a
surface term ≈ 6r/L (sub-linear as tiles shrink); rising density makes c(δ) ∝ δr³ (super-linear in N); a
hotspot pins one tile to one core; the cross-core per-tick barrier lets the slowest core gate the rest. The
levers are big tiles relative to r, bounded per-tile density, and a cheap per-entity cost — the last being
**looped keyframes on a basis**: motion as coefficients over a fixed temporal basis plus looped segments, so
a quiet entity (idle, drift, a built static object) commits **nothing** per tick (server and viewers
extrapolate from its last keyframe) and a keyframe commits only on a **delta**. That turns per-tick work from
O(entities) into **O(delta)** — the temporal analog of casync (a motion loop is a content blob on the same
OCI/casync face), a generalization of netphysd's silent-island digest-only tick — and ships only if its
extrapolation satisfies the vis-check bit-exactly.

## 5. Countermeasures (locked decisions)

- **Platform.** The base is this repo's **netphysd** (Morton order, leases, zones; `fz` is the internal
  transport); the glue is FDB **Flow** (C++20 coroutines). Game-logic guests are **Lean4 MicroC** (proved in
  Lean, emitted to C, no Lean runtime); the physics guest is **AVBD** (`interactor-avbd-guest`, rv64gc) for
  **interactability — grab/drag, holds, and meshing-pen manipulation**. Every guest ELF the system runs is
  published as a **pinned GitHub release** of its source repo and consumed sha-checked — the drive travels,
  so the release is the durable artifact.
- **GuestRV host surface.** The interpreter (today's FlowRV interpreter, the GuestRV rename pending) exposes
  an ECALL ABI including the Tuple layer. **No Godot runs as a host process**: Godot lives only as
  godot-sandbox guest ELFs on GuestRV and as offline asset authoring (Godot-CSG with the UV/skinning patch —
  the meshing-pen tech — plus `garment-dress`, `poseswap`), never on the runtime host. VRM assets keep
  **MToon** (no PBR bake); colours are validated in **OKLab** through a runnable checker, not by eye.
- **Social co-presence.** The secondary pillar: avatar presence in the shared world, voice, emotes, social
  roles (garrison's roles/strata), and teleport-to-friends — being with people and doing things together,
  not a mode.
- **Gates.** The **vis checker is first-class** — who-sees-whom is the correctness property of a social world
  and the "nothing localized" promise. It is the host AOI against a reference oracle (150 enter / 155 leave
  hysteresis, under-layer peers included), modelled on tidepool-fire's exhaustive GOLD
  every-player-sees-every-required-player check with planted controls that must fail, and it also gates the
  motion basis (looped-keyframe extrapolation ships only if the vis-check passes bit-exactly). The **BUGGIFY
  determinism gate** (two same-seed runs, bit-identical `Unseed`, no `SevError`) guards every simulator
  change; the nix devShell is the build gate; CI runs format, tidy and netphys over the non-vendored tree.
- **Content, save & share.** Assets and player creations ride the engine-guest envelope: a hero, a scene, a
  built structure is an **OCI/ORAS artifact** whose blobs are **casync content-addressed chunks** (the
  in-tree `FdbChunkStore`), served over HTTP/3 — the same packaging and block-level dedup the engine guest
  and the motion loops use, not a separate stack. Saving and sharing a creation is publishing its artifact.

**Standing constraints.** Commit, push and attribution rules follow the root `AGENTS.md` (push straight to
`main`; author and committer `K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>`; no AI attribution).
VR-Garrison-specific: work lands in the monorepo root tree, never inside `engine/` (the read-only vendored
Godot — never `git subrepo push` to it); a preflight failure under agent supervision stops for the operator;
nothing the work needs lives only off the travelling `/mnt/fire` drive.

## 6. Plan (standard work: one change to the running game, re-played by CUA)

1. **The main-loop slice** (done): the migratable tick kernel above, BUGGIFY-gated.
2. **Build in world with the meshing pen** — place and mesh a Godot-CSG primitive committed to the one shared
   world (SCULPT). The core mechanic, flat 3D.
3. **What you build is seen by everyone** — the vis-check differential plus the shared-world read path, so no
   item is localized; the first-class vis checker lands here, early.
4. **Save & share a creation** — publish a build as an OCI/casync artifact and load another player's.
5. **Social co-presence** — avatar presence, voice and emotes, social roles, and teleport-to-friends.
6. **Looped keyframes on a basis** — the per-entity-cost lever (O(delta) commits and fanout), measured
   per-core on the desk; its extrapolation gated bit-exactly by the vis checker.
7. **GuestRV ECALL ABI incl. `StoreTuple`** (`getRange`/`clear` on tuple keys), determinism-gated, and the
   **FlowRV→GuestRV rename** across the fork — each hidama toml's `Unseed` recorded just before, so the
   rename is proven bit-identical.
8. **Optional combat mode** — physics-melee via the AVBD guest, with any AI-Host / horde / squad content, as
   one activity among many rather than the spine.
9. **The rest of the garrison loop** (USE/COMMAND/TRAIN, POI, strata locks) and, last, **WebXR plus a
   headset** — a human playtest, since CUA wears none.

Each item lands only when the CUA play-through still passes, with its planted no-op control, and — where it
touches the simulator — BUGGIFY-green.

## 7. Follow-up

- **The gate passes** at `7605721`: across seeds the two same-seed runs give a bit-identical `Unseed`, node
  A reports 64 and node B 128 with no `SevError`, and the `NO_RESUME` control fails as planted. To re-run,
  build `fdbserver` via cmake/ninja in the nix devShell, build the guest ELF rv64imac, and run
  `FlowRVStoreGodotMainLoop.toml` twice per seed with `-b on` (the `-control.toml` must fail).
- **Open — the client.** Whether the player's client is a native Godot app that CUA drives or the browser
  page is unsettled, and with it the meaning of "no Godot in the running system" for the client side. The
  `client/` transport wrapper calls a WebTransport API the engine class may not expose, and the QUIC path to
  a deployed authority is unproven — resolve by a runtime connect, then by rewriting the wrapper to the
  engine's real API or adding that API to the engine.
- **Scale — two concerns, kept apart.** The "22,000 bots over UDP" challenge figure and the Rust-harness port
  live in [`design/tidepool-fire`](../tidepool-fire/PLAN.md); VR Garrison SNS owns the **one-shared-world
  per-core entity-capacity** model (§4), measured per-core on the desk. The content HTTP edge and a cheap-VPS
  run are backlog, cost-incurring and confirmed at the point of use.
- **Honest scope.** The near-term goal is one running slice the operator can watch played; the backlog is
  multi-PR; any capacity number is a desk measurement plus a modelled projection, not a live cloud run.
  XR/VR is last and needs a human, not CUA.
