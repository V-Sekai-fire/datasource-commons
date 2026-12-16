# A3 — VR Garrison SNS: a co-op dungeon crawl whose engine runs inside FoundationDB

**Owner:** iFire · **Planned:** 2026-12-15 · **Format:** A3 one-pager

## 1. Background

VR Garrison SNS is a co-op physics-melee dungeon crawler built on this repo — the V-Sekai FoundationDB
8.0 fork, whose additive "layers" are RISC-V guests and engines driven as FDB workloads and as the
**netphysd** cube authority. The game design follows a strict priority — **Pixel Dungeon VR > garrison >
VR Garrison SNS**, the earlier winning on conflict: Pixel Dungeon VR's physics-melee co-op gameplay is
primary; garrison's `DESIGN.md` supplies the architecture (one world, the six primitives
MOVE/USE/LAYER/SCULPT/COMMAND/TRAIN, a server-AI Host, POI/roles/strata, and the visibility rule) where it
does not contradict; VR Garrison SNS adds the name and the specifics. The world is internally 3D (SO3,
int64-µm frames); the public face is HTTP to a browser. The repo is a full-stack monorepo — `engine/`
(Godot 4.8, read-only), `client/`, `guests/{avbd,lean}`, `hidama-design/`, `tools/cua-driver`, all vendored
with git-subrepo; CI skips the vendored trees.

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

The Godot engine runs **as a GuestRV guest**, not a host process: its entire working state lives in the FDB
Tuple layer, so a running instance is resumable on any node from tuple data alone. The point is **live
migration** — moving a running guest between nodes — not save-games. The mechanism is **stateless re-step**
(the netphysd model): each tick reads its state from FDB, advances, writes it back and commits, and the VM
between ticks is disposable, so a fresh interpreter on another node continues bit-identically with no
VM-memory serialization. The end is a playable co-op dungeon crawl a human — and, in a flat window,
CUA-driver — plays in a browser.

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

## 5. Countermeasures (locked decisions)

- **Platform.** The base is this repo's **netphysd** (Morton order, leases, zones; `fz` is the internal
  transport); the glue is FDB **Flow** (C++20 coroutines). Game-logic guests are **Lean4 MicroC** (proved in
  Lean, emitted to C, no Lean runtime); the physics guest is **AVBD** (`interactor-avbd-guest`, rv64gc).
  Every guest ELF the system runs is published as a **pinned GitHub release** of its source repo and
  consumed sha-checked — the drive travels, so the release is the durable artifact.
- **GuestRV host surface.** The interpreter (today's FlowRV interpreter, the GuestRV rename pending) exposes
  an ECALL ABI including the Tuple layer. **No Godot runs as a host process**: Godot lives only as
  godot-sandbox guest ELFs on GuestRV and as offline asset authoring (Godot-CSG with the UV/skinning patch,
  `garment-dress`, `poseswap`), never on the runtime host. VRM assets keep **MToon** (no PBR bake); colours
  are validated in **OKLab** through a runnable checker, not by eye.
- **Order of work (Gall's Law).** Evolve from the running seed, one small change at a time, with
  **CUA-driver playing the vertical slice** as the acceptance at every step. Scope to one core mechanic plus
  one hook; cut under pressure.
- **Gates.** The **BUGGIFY determinism gate** (two same-seed runs, bit-identical `Unseed`, no `SevError`)
  guards every simulator change; a **vis-check differential** (host AOI against a reference oracle, 150
  enter / 155 leave hysteresis, under-layer peers included, with planted controls that must fail) guards the
  who-sees-whom rule that the cube demo got wrong. The nix devShell is the build gate; CI runs format, tidy
  and netphys over the non-vendored tree.
- **Content face.** Content and assets ride the engine-guest envelope: heroes, weapons and scenes are
  **OCI/ORAS artifacts** whose blobs are **casync content-addressed chunks** (the in-tree `FdbChunkStore`),
  served over HTTP/3 — the same packaging and block-level dedup the engine guest uses, not a separate stack.

**Standing constraints.** Commit, push and attribution rules follow the root `AGENTS.md` (push straight to
`main`; author and committer `K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>`; no AI attribution).
VR-Garrison-specific: work lands in the monorepo root tree, never inside `engine/` (the read-only vendored
Godot — never `git subrepo push` to it); a preflight failure under agent supervision stops for the operator;
nothing the work needs lives only off the travelling `/mnt/fire` drive.

## 6. Plan (standard work: one change to the running game, re-played by CUA)

1. **The main-loop slice** (done): the migratable tick kernel above, BUGGIFY-gated.
2. **Avatar MOVE** reads as a player move — the seed's cube becomes a built VRM/MToon hero (Godot-CSG +
   `garment-dress`/`poseswap`, authored offline), flat 3D.
3. **One server-AI Host unit** appears and advances — and the **vis-check differential lands here**, early,
   since visibility is the thing the cube demo got wrong.
4. **One physics-melee hit** (hit/block/strike) via the AVBD per-tick guest.
5. **GuestRV ECALL ABI incl. `StoreTuple`** (`getRange`/`clear` on tuple keys), determinism-gated, and the
   **FlowRV→GuestRV rename** across the fork — each hidama toml's `Unseed` recorded just before, so the
   rename is proven bit-identical.
6. **AVBD as the resident physics guest** (bodies, joints, holds) driving combat.
7. **Keyframe-interpolation scaling** on netphysd (O(delta) commits, lightcone halo, commit/step overlap) —
   the measured-not-live scaling number over the HTTP edge.
8. **Content layer:** heroes/weapons/scenes built from the art allowlist as OCI/ORAS artifacts over casync
   blocks (`FdbChunkStore`, `contrib/fz`), driven into FDB by GuestRV guest ELFs.
9. **The rest of the garrison loop** (USE/SCULPT/COMMAND/TRAIN, roles, POI, strata locks) and, last,
   **WebXR plus a headset** — a human playtest, since CUA wears none.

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
- **Open — scale and cost.** The "22,000 players" figure and the Rust-harness port live in
  [`design/tidepool-fire`](../tidepool-fire/PLAN.md); the content HTTP edge and a cheap-VPS scaling
  measurement are backlog, cost-incurring and confirmed at the point of use.
- **Honest scope.** The near-term goal is one running slice the operator can watch played; the backlog is
  multi-PR; any scaling number is a desk-loopback measurement plus a modelled projection, not a live cloud
  run. XR/VR is last and needs a human, not CUA.
