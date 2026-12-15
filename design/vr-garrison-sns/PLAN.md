# PLAN (2026-12-15): Godot engine as a GuestRV guest, live-migratable from the Tuple layer

## Context
VR Garrison SNS runs on this repo — the V-Sekai FoundationDB 8.0 fork, whose additive "layers" are RISC-V
guests + engines driven as FDB workloads and as the **netphysd** cube authority. netphysd already does
**island live-migration**: a zone's durable state lives in FDB under a lease and another node (the "ghost")
resumes the tick from the committed state (`NetphysLease.h`, `LEASE_STATE_TAG`, `readStateTick`/`readOpLog`
in `netphysd_main.cpp`). This plan applies that pattern to a **Godot-engine guest**.

Set up this session (local, unpushed — staging clone `/mnt/fire/5-repository/fdb-monorepo`, branch
`dev/monorepo-full-stack`): `datasource-foundationdb-layers` is now the full-stack monorepo via git-subrepo
— `engine/` ← `V-Sekai-fire/godot-4-8-stable@dev/4-8-main` (Godot 4.8 base, commit 203b0d9), `client/`
(+ grab/drag Phase 1), `guests/{avbd,lean}`, `hidama-design/`, `tools/cua-driver`;
`packaging/fly/garrison-bench` folded in; CI skips the vendored trees. **Pushed to branch
`dev/godot-mainloop-guestrv`; merging waits for the operator.** (pinmeld/the engine-assembler rename is dropped — no branch-assembly in a monorepo.)

## Goal (operator, 2026-12-15)
The Godot engine runs **as a GuestRV guest**, not a host process (decisions 20/21). Its entire working
state lives in the **FDB Tuple layer**, so a running instance is **resumable on any node from tuple-layer
data alone**. The point is **live migration** (move a running guest between nodes), **not** persistence /
save-games / "saving online data". The recommended mechanism for "somehow resumable from the tuple layer":

**Stateless re-step (the netphysd model).** The guest carries **no durable state in VM memory across
ticks** — each tick reads its state from FDB tuple keys at the start, writes it back + commits at the end;
the VM between ticks is disposable. So a **fresh interpreter on another node** reading the same tuple keys
continues bit-identically — migration needs no VM-memory serialization. (A VM-checkpoint model —
serialize registers + arena to tuple keys — is the fallback only if a later slice needs VM-resident state.)

## First slice (Gall's Law): the main-loop tick, migratable mid-run
A freestanding rv64i guest `godot_mainloop_guest.c` whose each iteration is self-contained and re-startable
at any tick boundary:
1. **read** `(tick, accumulator_usec)` from FDB (byte-get op 31, Tuple key e.g. `("godot","mainloop","tick")`);
2. **advance** the deterministic kernel of the loop — a fixed-timestep integer-µs accumulator (add the
   frame's µs; while accumulator ≥ `physics_step_usec`, emit a physics step and subtract), porting the
   essence of `MainTimerSync::advance` (`engine/main/main_timer_sync.cpp`; called from `Main::iteration`,
   `engine/main/main.cpp:4961`). **Integer µs → rv64i, FP-free, deterministic.** (The full double
   `advance_core` jitter/deficit logic is a later slice.)
3. **write** `(tick, accumulator)` back (byte-set op 30) and **commit** (op 21); loop until a host-seeded
   target tick, then **report** (op 1) and **exit** (op 93).

Keys reuse the FDB **Tuple** byte format in-guest (0x02 / 0x00→0x00 0xff / 0x00 terminator — byte-identical
to `FlowRVStore.cpp::encodeTuple`, ~line 174, and libfdb_c's TupleCodec). **No new ECALL** — op 30/31 carry
arbitrary Tuple byte keys; a dedicated `StoreTuple` ECALL (decision 3) is a later nicety.

**Migration demonstration (the acceptance):** run the guest to tick K and halt (interpreter A = "node A"),
then run a **fresh FlowRVStore interpreter against the same, un-reset FDB database** (= "node B") that loads
the same ELF and resumes K→N from the tuple keys. The final tuple-layer state must be **bit-identical** to a
single uninterrupted 0→N run. A real two-process/two-node migration is a later slice (netphysd already does
multi-node island migration).

## Critical files
- Reference (read-only): `engine/main/main_timer_sync.cpp`/`.h` (`MainTimerSync::advance`/`advance_core`),
  `engine/main/main.cpp:4961` (`Main::iteration`).
- Migration pattern to mirror: `fdbserver/netphys/NetphysLease.h`, `netphysd_main.cpp` (durable-tick CAS resume).
- Host interpreter + ECALLs: `fdbserver/workloads/FlowRVStore.cpp` (op 20 set, 21 commit, 22 get, 30
  byte-set, 31 byte-get, 1 report, 93 exit; `encodeTuple`).
- New guest: `fdbserver/workloads/guests/godot_mainloop_guest.c` + rv64i build line (model
  `guests/netphys_guest_build.sh`). Publish as a release of its source repo (decision 24) later.
- New test: `fdbserver/workloads/FlowRVStoreGodotMainLoop.toml` — runs the guest and, for the migration
  case, two guest invocations sharing one un-reset FDB DB, compared to a one-shot reference; register in
  `tests/CMakeLists.txt`. (Confirm at execution whether sharing the DB across two guest invocations needs a
  small host hook in `FlowRVStore.cpp` or is expressible in the toml; model on `FlowRVStoreByteSmoke.toml`.)

## Verification (the determinism gate is "done")
- Build `bin/fdbserver` via cmake/ninja in the nix devShell (decision 11); build the guest ELF rv64i.
- `bin/fdbserver -r simulation -f fdbserver/workloads/FlowRVStoreGodotMainLoop.toml -s <seed> -b on`, twice
  per seed and across seeds. Pass = fork-free, **bit-identical `Unseed`** on same-seed runs, the guest's
  `report` asserts the expected final tick, **and the migrated (resume-on-fresh-interpreter) final state ==
  the one-shot reference**.
- **Planted controls that must fail:** (a) a resume that skips the op-31 read-back (starts from tick 0) →
  diverges; (b) a mis-advance (wrong accumulator math) → wrong final tick.

## Standing constraints (unchanged)
- Author+committer `K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>`; sentence-case imperative
  subjects; **no AI/Claude attribution**. **Push/PR/merge wait for the operator; Claude never merges.**
- Work lands in the monorepo root tree (`fdbserver/workloads/…`, `tests/…`), **not inside `engine/`** (the
  read-only vendored Godot; never `git subrepo push` to godot-4-8-stable). nix devShell is the only gate
  (decisions 11/12); the drive travels.

---
*(Below: the prior VR Garrison SNS AGENTS.md — project context, the 29 locked decisions, Step 0, and the
backlog. The active task is the slice above; decisions 2/3/7/11/16/20/21/24 are load-bearing here.)*

**DROPPED (operator 2026-12-15): Babylon.js and its browser-render stack** — the Babylon.js client
renderer, WebGL/WebGPU/WebXR-via-Babylon, and `babylon-vrm-loader`/`babylon-mtoon-material` (decision 15's
Babylon client clause, 20's Babylon-in-browser clause, 21's babylon-vrm-loader clause, 22's "via Babylon",
25's Babylon-renderer clause, 28's Babylon frontend, backlog 1's "loaded in Babylon" and backlog 10's
WebXR-via-Babylon). **MToon stays** — decision 25's core holds (VRM assets keep MToon materials; no
MToon→glTF-PBR bake), colours still checked in OKLab (decision 22). The client/rendering stack is reconceived
under the Godot-as-GuestRV direction at the top of this file.

---

# AGENTS.md — VR Garrison SNS

*Guidance for agents working on **VR Garrison SNS** (a co-op physics-melee dungeon crawler on netphysd/GuestRV). This file **adds to** the repo's root `AGENTS.md` (which itself adds to
`/mnt/fire/AGENTS.md`) and never overrides it. Gall's Law governs the order of work: evolve from the running
seed and get CUA-driver playing it first. This document is the plan, written as an AGENTS.md (decision 23).*

## Context

VR Garrison SNS is built on three design sources in a strict **priority order — Pixel Dungeon VR > garrison >
VR Garrison SNS** (when they conflict, the earlier wins): **(1) Pixel Dungeon VR gameplay is primary** (co-op
physics-melee dungeon crawl, weapons/bosses/squads); **(2) garrison `docs/DESIGN.md`** provides the
architecture used where it doesn't contradict the dungeon gameplay (one world, the six primitives MOVE/USE/
LAYER/SCULPT/COMMAND/TRAIN, co-op vs a server-AI Host, POI/roles/strata, and the core **visibility rule**);
**(3) VR Garrison SNS** is the thinnest layer (our name, branding, specifics), yielding to both. Regardless of
the design priority, the **technical base stays netphysd** (decision 7). Internally 3D (SO3). Public face:
HTTP to a **Firefox** browser; the client/rendering stack is reconceived under the Godot-as-GuestRV
direction at the top of this file (**Babylon.js dropped; MToon kept**). Never WebGPU, never 2D.

**Gall's Law + the game-jam workflow drive the order** (decision 29): a complex system that works evolves
from a *simple* one that works; one built whole does not. So we do **not** build the 7-stage edifice and
reach a playable game at the end. We start from a system that **already runs**, lock scope to one **core
mechanic + one hook**, and build the **30-second vertical slice first** (start → play → win/lose → restart)
— that slice is Step 0, with **CUA-driver playing it in Firefox** as the win condition. Every later change
is one small edit to the running game, re-played by CUA; the CUA play-through is the gate at every step, and
~20% of any push is reserved for shipping (the pre-submission checklist on a clean copy).

**The seed (already runs): netphysd + the cube-sandbox net protocol** — `/mnt/fire/5-repository/
hidama-cube-sandbox` (`net/`, scene data, its own `flake.nix`) over netphysd, this fork's live cube
authority, running today. We **reuse the authority + wire protocol + scene data, not its `godot/` web
client** (Godot-in-Firefox is forbidden, decision 20). A thin **Babylon.js** page stands in front of the
same netphysd; VR Garrison SNS grows out of that pairing.

**CUA-driver = cua-tracer** (`V-Sekai-fire/interactor-cua-driver`, source at
`/mnt/fire/3-interactor/interactor-cua-driver`). On Linux: `cargo build --release -p cua-driver` →
`cua-tracer`; daemon + `call` drive a **Firefox window on X11** (`list_windows` → `get_window_state`
screenshot → `click`/`type`/`scroll`), tracing every call. **Not installed here yet** (build it in Step 0).
**Limit (state, doesn't block):** CUA drives a flat window and cannot wear a headset — Step 0 and early
play are flat 3D desktop/web with mouse input; VR/WebXR is a later backlog item.

## Step 0 — get CUA-driver playing the seed in Firefox  *(do this first; steps in DAG order — each depends only on earlier ones)*

1. **Install skills** *(no deps — first)*: the `preflight-postflight-checks` skill is already available;
   install **frontend-design** (`npx skills add anthropics/skills --skill frontend-design`, decision 28) and
   **`gamedev-skills/awesome-gamedev-agent-skills`** (decision 29), then read its `game-jam` workflow. These
   must be installed **in preflight, before any other step**.
2. **Preflight** *(depends on: 1)* — skill `preflight-postflight-checks` catches missing deps before
   building anything: nix devShell realizes; Fedora cua-tracer build deps present (`libX11-devel
   libXi-devel libXtst-devel libXrandr-devel libXfixes-devel libXcomposite-devel libxcb-devel wayland-devel
   dbus-devel openssl-devel pkgconf gcc`, rustup); `firefox` on PATH (yes, `/usr/bin/firefox`); **XWayland
   reachable** (session is Wayland `:0` — cua-tracer's Linux input is X11, so an `Xwayland` display must
   exist and Firefox launches with `GDK_BACKEND=x11`); the seed's `flake.nix` builds and netphysd starts
   from the nix devShell. **If any preflight check fails under agent supervision, STOP and require operator
   assistance** — report the exact failing dep and the fix, do not self-remediate (no unattended
   `dnf`/system installs, no config workarounds). Resume only on the operator's word.
3. **Build + install cua-tracer** *(depends on: 2 — build deps)*: copy `libs/cua/crates`,
   `libs/cua/Cargo.toml`, `libs/images/sandbox-images.json` beside `libs/cua-driver` (its path-deps),
   `cargo build --release -p cua-driver` as a background oneshot → `~/.local/bin/cua-tracer`; `--version`
   + `list-tools` confirm.
4. **Start netphysd + serve a minimal Babylon.js client page** *(depends on: 2 — devShell/seed; client
   designed with the frontend-design skill from 1)*: netphysd (our layer) from the devShell; the page
   reuses the seed's net protocol + scene data, **not** its Godot renderer (decision 20).
5. **CUA plays it** *(depends on: 3 cua-tracer + 4 served page)*: `cua-tracer serve` (daemon,
   `CUA_DRIVER_TRACE=<db>`); open **our own** Firefox window with a **fresh profile** (never the operator's)
   at the seed URL under `GDK_BACKEND=x11`; then one CUA loop with **the same `session` label every call**:
   `list_windows` → `get_window_state` → a foreground pixel `click`/drag that issues one **MOVE**.
6. **Postflight** *(depends on: all above)* — skill `preflight-postflight-checks`; leave no daemon/process
   holding the drive; record what ran.

**Pass (the canvas has no AX tree, so clicks read `unverifiable`):** a re-captured screenshot **differs**
*and* the world changed, with **one planted no-op click that must not move anything**. Because the engine
ticks on its own (physics/silent-island renew), the no-op control must be exact: let the world go quiet,
show the **world digest + screenshot are identical** across the planted no-op click, then show the real
grab/drag **changes the targeted cube**. That is "VR Garrison SNS is played by CUA-driver." Everything below
is measured by re-running this loop.

### Step 0 orientation — findings from the seed, 2026-12-14 (read-only; corrects the steps above)
- **The Babylon.js client already exists.** `hidama-cube-sandbox/index.html` is a working Babylon.js WebGL
  scene (`babylonjs@7.54.3`, `<canvas id="render">`, `ArcRotateCamera`, a wire↔Babylon basis transform,
  cubes picked via `scene.pick`). Step 0.4 is **reuse this page**, not author a new one. **Vendor Babylon on
  the drive** (not the jsdelivr CDN): the threaded-wasm engine needs a **cross-origin-isolated** page
  (COOP/COEP), and COEP `require-corp` blocks a plain CDN script — so vendoring is required, not just hygiene.
- **The seed's local engine *is* the AVBD guest.** `net/local-engine.mjs` loads `net/engine/cube-engine.mjs`
  — `interactor-avbd-guest` built as threaded wasm (`guest/build-wasm.sh TARGET=page`, commit `8079317`);
  one call = one 64 Hz tick, the same 64-byte ops in / frame out as netphysd. So the page can run the **real
  cube physics in-browser, server-free** (decision 17's AVBD, already integrated).
- **No MOVE op.** Actions are **GRAB / TAKE / RELEASE / RESET** (13-byte requests) plus **STATE** pose-pushes
  (100-byte EntityPacket). "Move a cube" = GRAB it, then drag (STATE pushes). Step 0 adds no new op.
- **The real-server wire is WebTransport (QUIC) datagrams** (`net/transport.mjs`) with **`serverCertificate
  Hashes` pinning** of a self-signed `fz_ca` leaf + a discovery endpoint for island owners — **not plain
  HTTP**. Standing up netphysd as that authority (QUIC + cert + discovery) is real work, and **Firefox's
  support for `serverCertificateHashes` is an open risk** (Chrome has it; Firefox historically did not) —
  to verify before any Firefox-against-real-netphysd step.
- **The seed flake builds only a Windows Godot export under Proton/Wine** (`nix build .#windows`). **Never
  build it** (decision 20); `nix flake show` only. It does **not** serve the page or start netphysd.
- **Net correction:** the smallest running slice (Gall's Law) is the page + its **local AVBD wasm engine**,
  cross-origin-isolated, **no netphysd / no WebTransport / no cert** — CUA grabs/drags a cube in Firefox.
  Real-netphysd-over-WebTransport (and the Firefox `serverCertificateHashes` question) moves to the backlog.

### CLIENT PIVOT (operator 2026-12-14): "use godot native", binaries posted to the website — reverses Babylon/no-Godot
Operator: "I changed my mind. please use godot native. You will post a copy of the binaries to the website."
REVERSES decision 20 (no Godot in the running system; Babylon.js client) and decision 25 (MToon-in-Babylon).
- **Client = a native Godot app** — the seed's `godot/cube_sandbox/` (Godot 4.8, Double Precision, Forward+),
  **not** the Babylon.js web page. The fly **website serves the native client binaries for download**.
- **Transport unchanged = WebTransport/QUIC + `serverCertificateHashes` pin** (the cert decision above applies):
  `cube_sandbox.gd` "opens a WebTransport session … pins the server's certificate from discovery," same
  `/zone` + `/cert-hash` + `zone` contract as the page (`cube_sandbox_config.gd`). The Windows export's
  `fdb_c.dll` is incidental (entities-zone engine `modules/sqlite`), **not** a direct-FDB client.
- **CUA drives the native Godot window** (X11) instead of Firefox (cua-tracer drives Godot/Unity windows).
- **Unknowns to resolve before/while building:**
  1. **Godot build WITH HTTP/3 + WebTransport — RESOLVED, already met by the pinned release (verified
     2026-12-14).** The engine fork `entities-zone` carries a native **`modules/http3/`**: `web_transport_peer.
     {h,cpp}`, `register_types.cpp` with `GDREGISTER_CLASS(WebTransportPeer)`, `config.py can_build→True`
     (compiled on every platform by default), and two backends — **`quic_picoquic_backend.cpp`** (native; the
     same picoquic as netphysd's `contrib/fz`) and `quic_web_backend.cpp` (web). The client calls it by name
     (`cube_sandbox_transport.gd`: `ENGINE_CLASS := "WebTransportPeer"`, `connect_to_url(url, cert_hashes)` =
     the `serverCertificateHashes` pin). Module files date Nov 11; the pinned release
     `v0.0.0-20261113200510-2bb0aa62247c` is Nov 13, so it includes the module and exposes the class — the
     "This build has no WebTransport" guard will not fire. **No engine rebuild needed**; the seed's existing
     `mkWindowsExport` on this release satisfies the requirement. (Runtime re-confirm when the export runs.)
     Local checkout `3-interactor/entities-zone` HEAD also has `dev/csg-vertex-attributes` merged — the
     decision-27 CSG patch coexists with http3. **Runtime verification exists:** the `entities-godot` engine
     flake builds `windows-template-double` with `module_http3_enabled=yes` and carries a Proton feature-check
     asserting `WebTransportPeer=true` (`double=true ELFScript=true WebTransportPeer=true`) — so building that
     output both caches the engine and PROVES the class is present. (Caveat honestly: the pinned *entities-zone
     release* commit `…2bb0aa62247c` is not in the local shallow checkout, so "release has WT" rests on source
     presence + Nov-11-module/Nov-13-release dating + the client's own reliance on it, not a direct read of the
     release ref; the from-source flake build is the hard proof.)
  2. **Grab/drag: ADD NOW (operator).** `cube_sandbox.gd` only draws the feed today ("Grab and drag are not
     here yet"). Implement grab/drag in it — send GRAB + STATE pose pushes mirroring the page's
     `transport.mjs` request + `sendState` and the GRAB/TAKE/RELEASE/RESET ops — so CUA actually grabs and
     drags a cube and the authority commits it (true "played" slice; planted no-op control).
  3. **Platform: Windows export under Proton/Wine (operator).** Reuse the seed flake's `mkWindowsExport`
     (`hidama.exe`/`.pck`, SERVER_HOST = the fly authority), which must be a Godot build with HTTP/3+WT
     (req. 1), and run it on this Linux desk under **Wine/Proton**; CUA drives that window
     (`windows-build-on-mac-wine` / walk-mode-under-Wine precedent). No Linux-native export for Step 0.
- **Authority unaffected:** the netphysd/FDB build (`bxf42oea4`) + fly deploy stand regardless of client; the
  website now also hosts the downloadable Godot binaries. Godot asset/CSG decisions (21, 27) still hold;
  decision 20's host-allowlist and decision 25's Babylon-MToon are superseded by native Godot.

### Engine cache — from-source Nix build (operator 2026-12-14: "please cache building the engine just in case")
**An engine flake ALREADY EXISTS** (operator pointed to `V-Sekai-fire/entities-godot/blob/main/flake.nix`):
no derivation to author — build its outputs and push. Local checkout `4-entities/entities-godot` is **shallow**
and on branch `dev/gltf-parallel-image-decode` (no flake there); `origin/main`
(`ebdefc4982074a10d68455d9173f84a988240fa9`) has the flake and is fetched. `nix flake show` of that rev
(needs `shallow=1`) lists `packages.x86_64-linux.{windows-editor-double, windows-template-double,
web-template-threads-double-webgl, web-template-threads-double-webgpu, proton, default}`. The two to cache:
- **`windows-editor-double`** — the double Windows editor (default modules; exports the project).
- **`windows-template-double`** — the double Windows `template_release` built with `clientModules` incl.
  `module_http3_enabled=yes` + `module_sandbox_enabled=yes` (ELFScript) — the binary that RUNS the client.
Build command (run AFTER the FDB build `bxf42oea4`; a Godot MinGW cross-compile is large and the desk is
CPU-saturated now):
```
cachix watch-exec v-sekai-fire -- nix build --no-link --print-build-logs \
  'git+file:///mnt/fire/4-entities/entities-godot?shallow=1&rev=ebdefc4982074a10d68455d9173f84a988240fa9#packages.x86_64-linux.windows-editor-double' \
  'git+file:///mnt/fire/4-entities/entities-godot?shallow=1&rev=ebdefc4982074a10d68455d9173f84a988240fa9#packages.x86_64-linux.windows-template-double'
```
Note: this flake builds Windows with **GCC-MinGW (`pkgsCross.ucrt64`), not llvm-mingw** — so its binary is
`godot.windows.*.double.x86_64.exe`, not the release's `.llvm.exe`; functionally the double Windows
editor/template with http3. Insurance + an engine we control; **not critical path** (the seed's
`mkWindowsExport` uses the pinned entities-zone release today). To take the very latest `main`, `git fetch`
first (may need a token if the repo is private). Reproducibility caveat: the flakeref pins a rev but the
working tree is shallow — a non-shallow checkout is cleaner for a durable rebuild.

### Grab/drag port sequence (operator 2026-12-14: "please port them test it works then swap to 100byte message")
**STATUS 2026-12-14: Phase 1 DONE and tested green (29/29 checks, 0 problems, local `godot.linuxbsd.editor`
headless).** Added `entity_packet.gd` `encode_request`/`decode_reply`/`encode_state` + `Op`/`Outcome`;
`holds.gd` (lifecycle port of `holds.mjs`); grab/drag input + datagram routing + player id in
`cube_sandbox.gd`; test `tests/cube_sandbox/grab_drag_test.gd` (byte-exact codec + Holds lifecycle + planted
controls that fire + scene-draw smoke). The raycast→STATE-push input path is written but runtime-verified
only (headless has no input/physics) — it is exercised in the live Step-0 CUA run. **Phase 2 is DEFERRED
(operator: "after end-to-end works live"): keep the 13-byte wire until CUA grabs/drags a cube end-to-end
against the deployed authority, THEN do the 100-byte swap as one coordinated ABI change.** The existing CI
test `cube_sandbox_test.gd` still needs its `contract-entity-packet` golden CSVs (`--golden=DIR`), an
unchanged dependency; my `entity_packet.gd` edits are purely additive so its golden round-trips are unaffected.

**Phase 1 — port grab/drag to the Godot client on the EXISTING wire, and test it works.** Mirror the page's
`holds.mjs` + `transport.mjs`: add to `entity_packet.gd` the 13-byte `encode_request(action,zone,gid,player)`
(big-endian), 5-byte `decode_reply` (outcome u8 + gid be32), `Op`/`Outcome` consts, and prop-payload write in
`encode` (angVel s16×3 @62, **tick u64 @68** — must be nonzero, `pushTickAt` = tick+1); add a `holds.gd` port
(grab→holding→releasing lifecycle, RELEASE on drop/timeout); add input to `cube_sandbox.gd` (raycast-pick a
cube on press → GRAB; drag → STATE pose pushes with classOwner=`(prop<<24)|player`, subIndex=zone, keyframe
≥ every 250 ms; release → RELEASE); route 5-byte replies to `holds`, 100-byte to the feed. **player** = a
client-chosen nonzero 24-bit id (tests use `PLAYER=101`). Test headless with the existing
`tests/cube_sandbox/` harness (`fake_transport.gd` + golden CSVs from `contract-entity-packet`), extended to
drive grab→reply→drag→release and byte-check `encode_request`/`decode_reply` against `entity-packet.mjs` (plant
a little-endian request that must fail). Needs a **Linux Godot 4.8 double binary** to run (fake_transport
stands in for `WebTransportPeer`, so http3/sandbox modules are not required for the logic test) — find a cached
one or fetch the entities-zone release's `godot.linuxbsd.editor.double.x86_64` asset.
**Phase 2 — swap the request to a 100-byte message.** Carry GRAB/TAKE/RELEASE as a 100-byte command-class
`EntityPacket` instead of the 13-byte frame. This is an **ABI change on BOTH sides**: `NetphysWire.h`/netphysd
(today it mandates the 13-byte request: "action u8 | zone be32 | gid be32 | player be32") AND the JS page, kept
in parity, plus the size-based datagram routing (100-byte requests must be told from the 100-byte STATE feed by
class, like the heartbeat command). Justified by "zstd will crush empty" — the mostly-zero padding is not a real
on-wire/stored cost. Do it only after Phase 1 is proven.

### Data/wire (operator 2026-12-14: "reuse the 100 byte entity packet. our strategy of zstd will crush empty")
Operator's words, recorded as given: reuse the 100-byte `EntityPacket`, and the mostly-zero fields are not a
real cost because "zstd will crush empty". (Mechanism unconfirmed in code: netphys datagrams route by exact
size and show no on-wire datagram compression; zstd most plausibly applies to the FDB-committed/stored bytes,
which compress the zero fields — not necessarily the UDP datagram.) Concretely for Phase 1: STATE pushes
reuse the 100-byte packet unchanged (`encode_state`), and GRAB/RELEASE stay the 13-byte request because the
authority **requires** it (`NetphysWire.h`: "action u8 | zone be32 | gid be32 | player be32"). The 100-byte
request is Phase 2 (deferred).

### LIVE 2026-12-14: the authority is deployed to fly.io prod (operator: "fly deploy because we test in prod")
**App `garrison-bench` is live.** Dedicated IPv4 `149.248.207.219` (no v6, so QUIC can't go to v6), 3 GB
`cube_data` volume, one `performance-1x`/4 GB machine (`896423b6734558`) in sjc. Image
`registry.fly.io/garrison-bench:one-node-cached-20261214` built on this desk from the freshly-cached fork
8.0 binaries (fdbserver `4slsazih`, netphysd `qn9ys61k`, seed `lpqk520f`, fdbcli `widyclx4`, libfdb_c
`jlzv1bl`) + the on-drive `mjc_world_guest.elf`, adapted from `hidama-fly-one-node/cube-sandbox-one-node`
(dropped fdbmonitor; app renamed). Config durable at `packaging/fly/garrison-bench/fly.toml`; build script at
scratch `garrison-image-build.sh`. **Proven up:** `https://garrison-bench.fly.dev/cert-hash` serves a valid
`serverCertificateHashes` pin (`PYsK8FE1H9LZKUidp7Lg…`) — so FDB configured+seeded, netphysd running, leaf
minted, hash served over TCP 443; UDP 443 carries QUIC. Cost ≈ $2/mo IP + ~$0.45/mo vol + the machine.
Zones 7777–7780, 16 cubes, MuJoCo guest (AVBD swap = decision 17, later). **Not yet proven:** the UDP/QUIC
path end-to-end (needs a WebTransport client to connect) and the game-jam website serving the client binaries.

**ENGINE / requirement-1 CORRECTION (2026-12-14): WebTransportPeer presence is NO LONGER "confirmed".** The
`entities-godot` from-source flake built + cached the Windows double template
(`godot.windows.template_release.double.x86_64…ebdefc4`), but its `godot-windows-template-checked` feature
derivation FAILED, reporting `double=true ELFScript=false WebTransportPeer=false`. That Proton/Wine run was
degraded (`/etc/machine-id` missing, "Could not load global script cache", dummy PhysicsServer) so the probe
may misreport — but it is NOT proof the modules are present either. So requirement-1 is OPEN again: the real
proof is building the actual client export and checking `cube_sandbox_transport.gd` `is_supported()` /
`ClassDB.class_exists("WebTransportPeer")` at runtime (the seed's `mkWindowsExport` against the pinned
entities-zone release `…2bb0aa62247c` is the critical path; the from-source flake was only insurance). If the
pinned release also lacks the class, the client cannot connect and the engine must be rebuilt with
`module_http3_enabled=yes` + `module_sandbox_enabled=yes` genuinely wired into the template.

### ENGINE http3 CLIENT DIAGNOSIS (2026-12-14, operator: "godot http3 is probably buggy. will need to fix")
Ground-truthed against the local `entities-zone` editor binary (has the module) + reading
`modules/http3/{web_transport_peer,quic_client}.h` and `quic_picoquic_backend.cpp`:
- **Two engine forks, and they differ.** `entities-zone` (local binary 679bf76) HAS `modules/http3` +
  `modules/sandbox`: WebTransportPeer/QUICClient/Sandbox/ELFScript all `class_exists=true`. But `entities-godot`
  (the flake I built for the "engine cache", rev `ebdefc49`) has **NO http3/sandbox modules** — `git ls-tree`
  shows none, and the cached Windows template has **zero** `WebTransportPeer`/`ELFScript`/`Sandbox` strings. So
  the flake feature-check was CORRECT (not a degraded-Wine false negative — my earlier claim was wrong;
  `class_exists` needs no machine-id). **The engine-cache build (entities-godot) was the WRONG fork for the
  client.** The client's engine is `entities-zone` (pinned release `…2bb0aa62247c`, the seed's `mkWindowsExport`).
- **The wrapper targets an API that exists in NEITHER fork.** `connect_to_url`/`get_available_datagram_count`/
  `get_datagram` are not bound in `entities-zone/modules/http3` either; `cube_sandbox_transport.gd` (its only
  commit is the initial add, 48a3376) was written speculatively against an imagined upstream-style WebTransport
  API. entities-zone's real `WebTransportPeer` is a `MultiplayerPeer`: `create_client(host,port,path)` + PacketPeer
  datagrams. **So the fix is to rewrite the wrapper to entities-zone's real API** (the wrapper is the designated
  adapter; `FakeTransport`/tests stay). Build the client export on **entities-zone**, not entities-godot.
- **`WebTransportPeer` is a `MultiplayerPeer`**, not the upstream datagram class. Client dial =
  `create_client(host:String, port:int, path:String)`; own methods `create_client`/`create_server`/`get_quic`;
  datagrams via inherited PacketPeer `put_packet`/`get_packet` (UNRELIABLE = QUIC datagram), or
  `QUICClient.send_datagram`/`receive_datagram`. Status via inherited `get_connection_status()`.
- **The picoquic backend runs its own network thread** (`picoquic_start_network_thread`) that pushes incoming
  datagrams to the client (`_push_incoming_datagram`/`_push_wt_incoming_datagram`), so `QUICClient::poll()`
  being a `// TODO` stub is NOT fatal — the net is pumped off-thread; `WebTransportPeer::poll()` drains roster.
- **Cert: there is NO `serverCertificateHashes` hash-pinning.** The backend has a "skip cert verification for
  self-signed" path and `QUICClient::set_tls_options(TLSOptions)` (standard chain verify). So the Godot client
  can ACCEPT the authority's self-signed leaf (connects) but does not truly PIN it — a security gap vs the
  browser page, not a connectivity blocker for the demo.
- **The concrete bug = the GDScript↔engine API mismatch.** `cube_sandbox_transport.gd` calls
  `connect_to_url(url, cert_hashes)` / `send_datagram` / `get_datagram` / `get_available_datagram_count`;
  none of those exist on the engine class. So `is_supported()` (which checks `class_has_method("connect_to_url")`)
  returns FALSE and the client never connects. **This is the first thing to fix.**
- **Fix options (undecided — see advisor):** (A) rewrite `cube_sandbox_transport.gd` to the engine's real API
  (`create_client(host,port,path)` + TLSOptions-accept-self-signed + PacketPeer datagrams) — small, client-only,
  gets a connection to garrison-bench now; pinning deferred. (B) add an upstream-style `connect_to_url` +
  `send_datagram`/`get_datagram` + real hash-pinning to the engine `WebTransportPeer` — larger, C++ in
  entities-zone, makes the client clean and the pin real. Next empirical step either way: a runtime connect of
  the local binary to `garrison-bench.fly.dev:443` to see how far the handshake/datagrams actually get.

### Step 0 — DECIDED sequence (godot-native client, prod-live on fly.io) — AUTHORITATIVE
A. **Authority — fly all-in app `garrison-bench`** (FDB + netphysd WebTransport authority + website):
   - Build FDB+netphysd via nix, **push to Cachix** (running: `bxf42oea4`). Author `packaging/fly/`: image from
     the Cachix-cached store paths (netphysd + fdbserver + fdbcli + seed + libfdb_c + AVBD `cube-8418597.elf`);
     `fly.toml` = **dedicated IPv4 + UDP service bound to `fly-global-services`** for the `:7443` QUIC edge +
     **TCP HTTPS for the website** + an **FDB volume**; entrypoint = single-node FDB bring-up + `seed` + netphysd
     `MTLS=0` (pin-only). Cert: netphysd mints its own self-signed leaf and serves the hash at `/cert-hash`
     (no code change).
   - **`fly deploy` to `garrison-bench`** — first cost-incurring step (dedicated IPv4 + volume + machine); confirm.
B. **Native Godot client** (binaries posted to the website):
   - Use a Godot build **with HTTP/3+WT** (req. 1). Build the seed's `godot/cube_sandbox` as the **Windows export
     under Proton** (seed flake `mkWindowsExport`, `SERVER_HOST` = the fly authority host).
   - **Add grab/drag to `cube_sandbox.gd`** (GRAB + STATE pose pushes).
   - **Post the Windows binaries to the fly website** for download.
C. **CUA plays (this Linux desk):** run the Windows export under **Wine/Proton**; build+install cua-tracer; one
   CUA loop (`list_windows` → `get_window_state` → foreground grab/drag on a cube), one `session` label; planted
   no-op control. **Pass:** screenshot differs AND the authority's world digest/cube changed; the no-op click
   changes nothing.
D. Push to Cachix throughout. **Commits/PR/push wait for the operator's word.**

### Step 0 SUPERSEDED → iterate in PROD LIVE on fly.io (2026-12-14, operator)
"Gall's Law requires iteration in prod live on fly.io — **both the website and the FDB layers**." So the
local `run_local.sh` desk build below is **shelved**; Step 0 deploys to fly.io and iterates there live, with
CUA playing against the fly-hosted prod in Firefox. Findings:
- **flyctl v0.5.34 installed, authed as the operator.** An app **`garrison-bench`** already exists (personal,
  **suspended, never deployed**) — the garrison fly placeholder; deploy Step 0 onto it (or a fresh app).
- **CORRECTION 2026-12-14: there IS cube-sandbox fly prior art on the drive** (the earlier "no fly.toml"
  claim was wrong). Reuse/adapt it rather than author from scratch: `5-repository/hidama-fly-offlive-page/`
  (with `cube-sandbox-fly/` and `cube-sandbox-one-node/` subdirs — an existing cube-sandbox fly deploy),
  `5-repository/hidama-fly-one-node/` (one-node FDB on fly), and `hidama-fdb-fly-spike/` (in both
  `3-interactor/` and `5-repository/`). The repo's own `packaging/docker/Dockerfile` is the stock upstream
  FDB image (Rocky base), not netphysd-specific. An Explore pass is surveying the prior art to pick the
  closest all-in (FDB + netphysd QUIC + website) starting point and what it's missing.
- **Prior art on the drive:** skills `fdb-fly-tls-rotation`, `bao-fly-mtls-tunnel`, `fly-kms-bao-seal`
  (FDB-on-fly with TLS/mTLS and Bao KMS seal) — read before wiring certs.
- **The page points anywhere** (`config.mjs`): `?gw=https://host/zone&disc=https://host/cert-hash&zone=N`,
  or a `<meta name="hidama-server">` injected at publish; browser pins via discovery `/cert-hash`
  (serverCertificateHashes). So the site on fly needs only to serve the static page + inject the authority host.
- **Open risks to resolve before/while building:** (1) fly.io UDP/QUIC reachability for the WebTransport
  authority (netphysd terminates QUIC itself via `contrib/fz`/picoquic — needs a dedicated IP + UDP service;
  fly's HTTP proxy won't terminate WebTransport). (2) FDB persistence + machine sizing on a small fly machine
  (single-node FDB + netphysd stepping one island — tight; smoke-test scale only). (3) cert: pin-only
  (serverCertificateHashes, MTLS=0) works with any host/IP and needs no public CA — the likely fly path.
- **Build:** still the long gcc-16 compile, but targeted to a **linux/amd64 container image** for fly
  (netphysd + fdbserver + libfdb_c + the AVBD `cube-8418597.elf`), not a desk `build/bin/`.
- **tailscale funnel / $12 server: moot for prod** now that prod is fly.io (keep for a side measurement only).
- **fly WebTransport feasibility (verified 2026-12-14, web):** fly does **not** officially support QUIC/HTTP3
  at its edge (roadmap, no timeline), BUT a **custom QUIC server runs on fly** via a **dedicated-IPv4 UDP
  service** if it (1) **binds to the `fly-global-services` address** (UDP over public IPv6 is unsupported;
  fly rewrites IP not port, no per-flow LB), (2) terminates QUIC/TLS itself (netphysd does, via `contrib/fz`
  /picoquic), and (3) does its own path-MTU discovery (fly eats ~24 MTU bytes; our 100-byte packets are far
  under). The browser uses self-signed **`serverCertificateHashes`** (pin-only, ≤14-day cert) — no CA/ACME on
  the QUIC edge; TCP `0.0.0.0` is only for the static-site HTTPS + health checks. Community reports confirm
  QUIC/HTTP3/WebTransport working under these constraints. **Integration point to verify: can netphysd's QUIC
  socket bind to `fly-global-services`** (vs a hardcoded addr)? — a small additive env knob if not.
  The in-house `fdb-fly-tls-rotation` prior art (`weftspun-fdb`) was **server-to-server mTLS FDB and is
  destroyed**; our deploy is a single-machine all-in app, not that 3-machine HA shape.
- **CERT STRATEGY (operator revised 2026-12-14): KEEP the self-signed CA chain + `serverCertificateHashes`
  pin; the authority serves its OWN cert hash.** This is netphysd's existing behavior, unchanged: `mintLeaves`
  mints a server leaf from a stable seeded CA and writes `server-cert-hash.b64url`; the discovery endpoint
  (`/cert-hash` on `NETPHYSD_HASH_PORT`) serves that hash; the page pins it via `serverCertificateHashes`
  (`config.mjs resolveCertHashes`) to connect over HTTP/3. **No public CA, no DNS-01, no domain** — and fly's
  managed cert is NOT reused (it can't be: fly's proxy doesn't forward QUIC and never exposes its key; the
  "reuse" is the *authority serving its own hash*, which the discovery endpoint already does). The ≤14-day
  pin limit is not an operational burden: netphysd auto-re-mints the short-lived leaf from the stable CA on a
  reload tick with no dropped sessions, and the browser/client re-fetches the current hash each connect. **No
  cert code change** — the earlier DNS-01 public-CA idea is dropped per operator.
  **Face-value reading of "reuse the fly cert calling itself for the hash" (to settle at `packaging/fly`
  time):** the discovery fetch of the cert hash (`/cert-hash`) rides fly's own trusted HTTPS (TCP), while the
  QUIC/WebTransport endpoint stays self-signed + `serverCertificateHashes`-pinned. Design knot for the fly
  config: both the client (`cube_sandbox_config.gd`) and the page (`config.mjs`) build the session URL and the
  discovery URL from **one host with no port** — so `/cert-hash` must answer on **TCP 443** (behind fly TLS;
  confirm the hash endpoint speaks plain HTTP so fly can terminate it) and the QUIC session must be on **UDP
  443 on the same host** (not `:7443`), OR `SERVER_HOST` must carry an explicit port and a matching TCP-TLS
  service. Resolve this when authoring `fly.toml` (dedicated IPv4: UDP 443 → `fly-global-services` for QUIC,
  TCP 443 → the site + `/cert-hash`).

### [SHELVED] Step 0 local desk build — kept for reference; superseded by fly.io prod above
### Step 0 — OPERATOR CHOSE REAL NETPHYSD OVER WEBTRANSPORT (2026-12-14)
The first CUA-played slice stands up the real authority, not the server-free local engine. Concretely, driven
by `fdbserver/netphys/run_local.sh`:
- **Run recipe:** `run_local.sh` brings up a fresh single-node FDB 8.0 cluster, seeds it (guest ELF as the
  content-addressed asset + cube world + REBAC), and runs **netphysd on `:7443` (WebTransport) + `:7444`
  (discovery/hash)**. For the browser use **`MTLS=0`** ("browser-facing pin-only" = `serverCertificateHashes`)
  and **`BAO=0`** (urandom CA seed; the `BAO=1` path needs the Windows Bao creds + `../fdb-fork/bao-fdb`).
- **Build is cold** (no `build/bin/*`, no `build/CMakeCache.txt`): Step 0 needs a dev-shell cmake configure +
  `ninja fdbserver netphysd seed` (long gcc-16; run as a **systemd user oneshot**, `service-oneshot-jobs`).
  nix is present (Determinate 3.24.3). Firefox is **162.0** (recent; pin-only WebTransport expected to work —
  the live connect in Step 0.5 is the real proof).
- **Guest ELF (decision 17/24):** `run_local.sh` defaults `GUEST_ELF` to MuJoCo (`mjc_world_guest.elf`, the
  only guest on the drive at `/mnt/fire/5-repository/netphys-guests/`). The page's local engine is the **AVBD**
  guest (`interactor-avbd-guest` @ `8079317`), so for client/server parity Step 0 points `GUEST_ELF` at the
  **AVBD `cube.elf` from a pinned release** — which is **not on the drive** and has no source checkout here, so
  fetching it is a Step 0 dependency (possibly needing a minted token). Transitional fallback if the AVBD
  release is unreachable: bring the pipeline up on the on-drive MuJoCo ELF first, then swap to AVBD.
- **tailscale funnel (operator offered):** available, but funnel is **TLS-over-TCP** and WebTransport is
  **HTTP/3 over QUIC (UDP)**, so funnel cannot proxy `:7443`. CUA's Firefox is on this desk, so localhost
  reaches netphysd directly with the pin-only cert — funnel isn't needed for Step 0. For a remote/trusted-cert
  need later, `tailscale cert` for the node's MagicDNS name fits better than funnel.
- **AVBD guest ELF:** fetch from the **public** release `V-Sekai-fire/interactor-avbd-guest` tag
  `avbd-guest-8418597`, asset `cube-8418597.elf` (5.85 MB, no token). Commit `8418597` ≠ the page's wasm
  engine commit `8079317` — verify client/server frame parity (ABI is stable, fine for the smoke test).
- **Build route (DECIDED):** `nix build --dry-run .#fdbserver .#netphysd .#libfdb_c` on 2026-12-14 shows
  **no Cachix hit** — the base `foundationdb-vsekai-8.0.1` tree compiles from scratch (gcc-16, ~30 min+).
  (`v-sekai-fire.cachix.org` is a configured substituter, but these derivations aren't in it.) Building the
  packages separately would recompile the shared tree per output, so use the **dev build**: `nix develop`
  → one cmake configure into `build/` → `ninja fdbserver fdbcli seed netphysd` (one tree compile, all
  targets linked; exactly run_local.sh's `$BUILD` layout). Long gcc-16 compile → **systemd user oneshot**
  (`service-oneshot-jobs`), not foreground. The cmake **configure is the preflight gate**: if it fails under
  agent supervision, STOP and report (decision 19).

### Cachix (operator: "push cachix as often as possible", 2026-12-14)
Build the **nix outputs** (store paths), not a loose dev `ninja` build, so every artifact is pushable to
`v-sekai-fire.cachix.org`. Build under **`cachix watch-exec v-sekai-fire -- nix build …`**, which pushes each
path as it is realized (as-often-as-possible). Then the **fly builder and every future/other-desk build
substitute from Cachix** instead of recompiling (the base tree is a ~30-min gcc-16 compile with no current
cache hit). Local auth: `~/.config/cachix/cachix.dhall` carries the operator's token (the v-sekai-fire owner),
so pushes use it; `CACHIX_AUTH_TOKEN` is unset but not needed locally. CI already pushes via
`CACHIX_AUTH_TOKEN` (`flakehub-publish.yml`). Cost note: the existing per-output derivations each recompile
the shared base (N× compile); a combined single-derivation output would be one compile — a later optimization,
not done yet. The fly image is built **from these cached store paths** (netphysd + fdbserver + fdbcli + seed
+ libfdb_c), so the image build pulls from Cachix rather than recompiling.

### Operator-offered resources (for LATER, not local Step 0)
- **tailscale funnel** — public HTTPS (TCP); see WebTransport/QUIC caveat above.
- **1 × $12 server** from `arjaythedev/twelve-dollar-server-challenge` — a cheap VPS for the backlog's
  **22k scaling measurement** (decision 5), a public OpenCSTP/HTTP edge (decision 13), or a remote
  WebTransport tester. Provisioning a cloud server is cost-incurring + outward-facing → confirm with the
  operator at the point of use; not needed for the local Step 0 loop.

## Backlog — each item is one change to the running game, re-played by CUA afterward (player-visible first)

1. **Avatar MOVE** reads as a VR Garrison SNS player move (the seed's cube → a VRM/MToon hero avatar **built**,
   not borrowed — Godot CSG with the UV/skinning patch + `interactor-garment-dress` / `3d-character-poseswap`
   (decision 27), authored offline — loaded in **Babylon.js** via babylon-vrm-loader), real-3D desktop.
2. **One server-AI Host unit** appears and advances; CUA sees it move — and the **vis-check differential
   lands here** (decision 26), early, since visibility is what the cube demo got wrong.
3. **One physics-melee hit** (Pixel Dungeon VR's hit/block/strike) via the **AVBD** per-tick guest
   (`interactor-avbd-guest` `cube.elf`, rv64gc; replaces `mjc_world_guest`; same ecall/opcodes) — consumed
   as a **pinned repo release**, not a local build (decision 24).
4. **Rename `FlowRV`→`GuestRV`** across the fork (record each hidama toml's `Unseed` *just before*, so the
   rename is proven bit-identical) — internal, invisible to the CUA play-through, which must still pass.
5. **Expose a sufficient GuestRV ECALL ABI incl. the Tuple layer** (`StoreTuple`): `getRange`/`clear` on
   tuple keys; determinism-gated.
6. **AVBD as the resident physics guest** proper (bodies/joints/holds), driving combat; riscv toolchain in
   the flake per `interactor-avbd-guest` (llvm clang-unwrapped + lld + riscv64-sysroot + elan/slangc).
7. **Keyframe-interpolation scaling** on netphysd (`O(delta)` commits, lightcone halo, commit/step overlap)
   + the **measured-not-live 22k** number over the HTTP edge.
8. **OpenCSTP `cstp/1` content layer** (`contrib/fz`): heroes/weapons/scenes as manifests+blobs; the B.3
   HTTP gateway is the Firefox content edge; gated by the §11 conformance cases. Content **built** from the
   allowlist (decision 27): procedural pipeline based on `interactor-garment-dress`, Godot-CSG geometry
   (UV/skinning patch) + `3d-character-poseswap`, authored offline; **GuestRV guest ELFs drive the
   parametric/procedural logic** (no host Godot, decision 20) into FDB.
9. **The rest of the garrison loop:** USE/SCULPT/COMMAND/TRAIN, roles/abilities, POI, strata locks.
10. **Web XR** (WebXR over WebGL2) + a VR headset — last, since CUA can't wear one (human/headset playtest).

## Verification (nix devShell is the only gate — no CI; long builds as systemd user oneshots)

- **The CUA play-through (Step 0) is the gate at every backlog step** — it replaces a final-stage playtest;
  re-run it after each change, with its planted no-op control.
- **Preflight + postflight** (skill) bracket each working session to catch missing deps and leave the drive
  clean (the drive travels; nothing the work needs may live only off it). **A failed preflight under agent
  supervision halts the run and requires operator assistance** (decision 19) — no silent self-remediation.
- **Visibility ("vis") checks are a first-class gate** (decision 26): a vis-check differential (host AOI/
  proximity vs a reference oracle, byte-exact, 150/155-unit hysteresis, under-layer peers included) runs
  with planted controls that must fail — this regressed the cube demo and must not regress VR Garrison SNS.
- Any change touching the simulator keeps the **BUGGIFY determinism gate** (two same-seed runs, bit-
  identical `Unseed`, no `SevError`). GitHub Actions are disabled; `nix develop`/`nix build`/`nix flake
  check` are the proofs (AGENTS.md "three places" collapses to CMake + `netphysToolTargets`, run by hand).

## Commits / PR (per AGENTS.md — overrides the session attribution reminder)
Branch off `main`; one small PR per backlog item. Author **and** committer `K. S. Ernest (iFire) Lee
<fire@users.noreply.github.com>`; sentence-case imperative subjects; **no** conventional/component prefixes;
**no AI/Claude attribution lines**. Push over an OpenBao-minted GitHub App token (redact `://[^@]*@`).
**Push and PR wait for the owner's word.**

## Honest scope
Step 0 is the whole near-term goal: a running game CUA plays in Firefox. The backlog is multi-PR and grows
the seed; "22k" is a desk loopback measurement + a modelled projection over the HTTP edge, not a live AWS
run and not the challenge UDP protocol. Each item lands only when the CUA loop still passes (and, where it
touches the sim, BUGGIFY-green). XR/VR is last and needs a human, not CUA.

---

## Appendix — owner decisions (locked this session)
1. Drop gdrel / the hidama-logic-language layer entirely for now.
2. Rename `FlowRV` → `GuestRV` (collided with FDB Flow).
3. GuestRV exposes a sufficient ECALL ABI incl. the **Tuple layer** (`StoreTuple`).
4. Game-logic guests are **Lean4 MicroC** (TrustLean, proved, emitted to C, no Lean runtime, rv64gc).
5. "22,000" = desk `--sim`/loopback **measured** number (22,750 is the *modelled* AWS ceiling; no live claim).
6. "Reuse FLOW" = FDB **Flow** (C++20 coroutines), `.#fdb-runtime` / netphysd-flow (no fdbserver recompile).
7. Base platform = this repo's **netphysd** (Morton, leases, zones; `fz` is internal transport).
8. Port the Rust harness (`crates/bridge` reverse proxy + `tide-bot` bots) as **pure logic into MicroC
   guests** — Rust can't run as-is on GuestRV; host keeps the sockets; deliverable is a **webserver**;
   outward proxy is **HTTP to Firefox**; content face = OpenCSTP B.3.
9. Vendor any external source with **git-subrepo** under `contrib/` (format/tidy-exempt).
10. Live design repo = `V-Sekai-fire/hidama-netphysd`; `hidama-fdb` is archived.
11. **Must use the nix devShell.**
12. **Disable GitHub Actions; the nix devShell is the ONLY gate** (neutralize `.github/workflows/*.yml`;
    settings-level disable waits for the owner).
13. Be a reference implementation of **OpenCSTP `cstp/1`** (`/home/setup/Downloads/OpenCSTP-1-1.pdf`;
    owner iFire is a listed contributor) — content distribution, real-time out of scope; reuses `contrib/fz`;
    B.3 HTTP gateway = the Firefox content edge; done = §11 conformance cases pass.
14. Game is **VR Garrison SNS**, **internally 3D** — SO3 + 3D transforms, int64-µm frame, **no 2D shortcut**.
15. **Game design priority: Pixel Dungeon VR > garrison > VR Garrison SNS** (earlier wins on conflict). Pixel
    Dungeon VR's physics-melee co-op dungeon-crawl gameplay (weapons/bosses/squads) is primary; garrison
    `DESIGN.md` provides the architecture (one world, six primitives, AI Host, POI/roles/strata, the
    visibility rule) where it doesn't contradict; VR Garrison SNS = name/branding/specifics. Technical base stays
    netphysd. Client = **Babylon.js** real-3D, desktop + Web XR (WebXR/WebGL2, **not** WebGPU); content via
    OpenCSTP.
16. **Gall's Law:** evolve from the running cube-sandbox seed; **CUA-driver** (cua-tracer,
    `interactor-cua-driver`) plays it in Firefox as the earliest and ongoing acceptance; CUA drives a flat
    window (no headset → XR/VR is a later human playtest).
17. **Physics guest = AVBD, not MuJoCo** (operator 2026-12-07): the netphys cube world moves to AVBD
    (`interactor-avbd-guest` `cube.elf`, rv64gc, same ecall/opcodes); AVBD covers rigid/skeleton/soft bodies.
18. **Preflight + postflight dep checks** (skill `preflight-postflight-checks`) bracket each session.
19. **If preflight fails under agent supervision, require operator assistance** — stop, report the failing
    dep and fix, do not self-remediate; resume only on the operator's word.
20. **Host runtime is a short allowlist — no Godot anywhere in the running system.** The running host is
    **only**: **Firefox** (the client), **FDB**, **our layers** (netphysd / fdbserver workloads / the GuestRV
    interpreter), and the **guest ELFs loaded on GuestRV**. **No Godot runs as a host process** (not
    headless, not an editor), **and no Godot runs inside Firefox** (no Godot web export, no Godot wasm). The
    **Firefox client is Babylon.js** (reuse the Babylon.js engine: WebGL2 + WebXR, **not** WebGPU), loading
    glTF/VRM content over HTTP from our layers — not Godot.
21. **Godot lives only as godot-sandbox guest ELFs on GuestRV** (forma dropped):
    - **`V-Sekai-fire/entities-godot` is a *source/reference only*** (the V-Sekai Godot fork, Sandbox module):
      the source for the **godot-sandbox guest programs** and for **offline asset authoring**. It is **never
      run on the host and never shipped to Firefox** (decision 20). Any Godot invocation (asset import) is an
      **offline build-time step**, off the runtime host.
    - **"godot in guest ELF":** content-generation and game logic run as **rv64 guest ELFs on GuestRV** —
      godot-sandbox guest programs (Lean / AVBD / MicroC → rv64gc) built for the godot-sandbox API, run by
      **our layer** (GuestRV), producing state/content into FDB, served over HTTP to the WebGL2 client. Same
      guest-ELF ABI the netphysd guests use; skill `lean4-riscv-guest` builds them (incl.
      `ignore_text_section`). **Procedural content generation is a GuestRV guest**, never a host/browser Godot.
    - **godot-vrm / Blender VRM addons** are **offline authoring only** (not host runtime): the Godot
      VRM/MToon import addon and `saturday06/VRM-Addon-for-Blender` produce VRM/glTF assets that become
      content blobs served via OpenCSTP (decision 13) and drawn by the **Babylon.js** client.
22. **Check colours in OKLab through a color checker.** Any colour decision (Babylon.js client palette,
    materials, UI) and any CUA-captured render is validated in **OKLab** via a runnable **color checker**
    (the `dataviz` skill's OKLab/OKLCH validator), with a planted off-colour control that must fail — not
    judged by eye.
23. **Deliver this plan as an `AGENTS.md`** — a new AGENTS.md for the VR Garrison SNS work that **adds to** the
    repo's root `AGENTS.md` (per `/mnt/fire/AGENTS.md`: "repository's own AGENTS.md adds to these and wins").
    It does **not** overwrite the fork's root AGENTS.md rules. Exact path to confirm on execution.
24. **Publish every guest ELF we use as a repo release.** Any rv64 guest ELF the system runs (AVBD
    `cube.elf`, netphysd/GuestRV guests, godot-sandbox guests, MicroC guests) is **built and published as a
    GitHub release of its source repo** (e.g. `interactor-avbd-guest`, `interactor-lean-guest`) and consumed
    **pinned by that release** (sha-checked), never an ad-hoc local build. Provenance + reproducibility; the
    drive travels, so the release is the durable artifact.
25. **No baking VRM/MToon to PBR.** The Babylon.js client renders **MToon directly** (babylon-vrm-loader +
    babylon-mtoon-material); VRM assets keep their MToon materials — no MToon→glTF-PBR bake.
26. **Absolutely replicate the visibility ("vis") checks** — the core who-sees-whom / AOI rule (garrison
    `DESIGN.md` "Two spaces": straight-line distance, **150 enter / 155 leave** units; a layer is a movement
    permission, never a separate visibility world — a Vault player under a crowd is still sent every one of
    them). **This was a major bug in the cube demo.** So it gets a dedicated **vis-check differential gate**
    (host AOI/proximity vs a reference oracle, byte-exact) with **planted controls that must fail** (e.g. a
    hysteresis-off single-radius check, a dropped under-layer peer), and the Babylon.js client is sent
    exactly what the server says is visible — the client never drops a peer the rule includes.
27. **Art-asset allowlist — build, don't borrow.** **No reused/third-party art** except: (a)
    `V-Sekai-fire/interactor-garment-dress` — the **base for the procedural-generation pipeline**; (b)
    `V-Sekai-fire/3d-character-poseswap`; and (c) **anything constructed via Godot CSG** with **our UV +
    skinning-attributes CSG patch** — it lives in **`V-Sekai-fire/entities-godot` branch
    `dev/csg-vertex-attributes`** (confirmed by operator) — plus skills `godot-gltf-csg-box` /
    `anny-to-csg` / `scenetree-mcp-gltfdocument-csg-export`. CSG construction is an **offline** build step (no host Godot,
    decision 20); its glTF/VRM output keeps MToon (decision 25), colours checked in OKLab (decision 22), and
    the mesh is served as content via OpenCSTP.
28. **Install the `frontend-design` skill** — `npx skills add anthropics/skills --skill frontend-design`
    (a setup step, run at execution with operator authorization) — and use it to design the **Babylon.js
    client** frontend/UI (consistent with the OKLab colour gate, decision 22).
29. **Install `gamedev-skills/awesome-gamedev-agent-skills` (the newer repo) and use its `game-jam`
    workflow** (setup step, operator authorized). The game-jam playbook governs cadence: scope to the clock,
    **one core mechanic + one hook**, **vertical slice first** (the 30-second start→play→win/lose→restart
    loop = Step 0, CUA-played), reserve ~20% for shipping, and run its **pre-submission checklist on a clean
    copy** (build runs from an extracted artifact, controls shown, no soft-locks, web build playable
    in-browser). Feature triage default under pressure = **cut**. Related skills it names (`prototype-fast`,
    `itch-publish`) are optional. (Re-read the workflow from this newer repo on install — it may differ from
    the older `litokey` copy.)

## Appendix — inferences to verify before building
- MicroC emits plain C with no Lean runtime (decision 4); AVBD guest is Lean→slangc→C++→rv64gc, not MicroC
  — reconcile which guests are MicroC vs AVBD-Lean when that code is touched.
- **`entities-godot` (unverified here):** confirm it carries the Sandbox/libriscv module and can build the
  godot-sandbox **guest programs** as rv64 ELFs (with the `ignore_text_section` fix for Lean guests); it is
  never run on the host or shipped to Firefox (decision 20).
- **Babylon.js MToon path:** confirm a VRM/MToon loader for Babylon.js (babylon-vrm-loader +
  babylon-mtoon-material) renders MToon **directly** — **no baking VRM→PBR** (decision 25); colours checked
  in OKLab (decision 22).
- **AGENTS.md delivery path** (decision 23): confirm where the VR Garrison SNS AGENTS.md lives (e.g. a
  `packaging/vr-garrison-sns/AGENTS.md` or the cube-sandbox area) so it adds to, not replaces, the root file.
- **Art pipeline split (decision 27):** the UV/skinning-attributes CSG patch is confirmed to live in
  `V-Sekai-fire/entities-godot` branch `dev/csg-vertex-attributes` (head `6487658`) — an **engine-side
  Godot CSG module** change (`modules/csg/csg_shape.cpp` +270/-20, `csg.{cpp,h}`, `gdtype.cpp`, CSG tests),
  so it belongs to the **offline Godot-CSG authoring build**, never host runtime. The branch is 9 ahead /
  **1071 behind** main, so it needs a rebase onto current entities-godot main before use. Still to confirm:
  that
  `interactor-garment-dress` is usable as the procedural base, and which part is a GuestRV guest
  (parametric/procedural logic) vs an offline Godot-CSG build step (mesh construction) — they must not
  require a host/browser Godot.
- The `crates/bridge` job is routing/framing (unread — may be a WebSocket↔UDP relay).
- OpenCSTP B.3 == the Firefox HTTP edge (decisions 8/13).
- The seed renders in Firefox and netphysd starts from the devShell (Step 0 preflight confirms, before any build).
