# The cube sandbox

> A networked-physics cube sandbox. The client is a native Godot build for Windows (Forward+ on
> Vulkan); the authoritative physics lives in [hidama](https://github.com/V-Sekai-fire/hidama-fdb), a
> strong-consistency relational-logic store on FoundationDB, reached over HTTP/3 WebTransport. Builds on
> hidama's [edge & transport](https://github.com/V-Sekai-fire/hidama-fdb/blob/main/docs/design/edge-transport.md)
> design and the 100-byte `contract-entity-packet` wire format. The Babylon.js web client was removed on
> 2026-12-08; its history is in git.

## Decisions

- **Authority is the store's, not the client's.** Grab, take and release are opcodes the client sends
  over WebTransport; the owning netphysd applies each in one strict-serializable guarded commit (the
  FlowRV referee), so two clients contending for a cube serialize to exactly one winner and the world
  never forks. The client predicts; the commit decides.
- **The wire is 100 integral bytes.** State rides the fixed EntityPacket — position in micrometres,
  velocity and acceleration as Int16 codes, a swing-twist rotation, a hybrid logical clock — all
  little-endian, no floats on the wire. The client decodes it and dead-reckons between snapshots.
- **Prediction is exact and shared.** Both ends compute the same displacement with integer Makima
  dead-reckoning (modified-Akima over the velocity samples), every rounding written down, so the
  client's predicted position and the committed authority agree to the micrometre.
- **One native build.** The client is the Godot cube sandbox for Windows (Forward+ on Vulkan). It
  covers desktop and, through OpenXR, PCVR. The web client is gone.

## The wire

The `net/*.mjs` files named below were the removed web client's ports of the spec; they are in git
history (before 2026-12-08). The Godot client's codec is `godot/cube_sandbox/entity_packet.gd`.

The EntityPacket is 100 little-endian bytes (`spec/Hidama/EntityPacket.lean`):

| Offset | Field | Type |
|-------:|-------|------|
| 0  | `gid` | UInt32 |
| 4  | `posUm` (x,y,z) | 3 × Int64, micrometres |
| 28 | `vel` (x,y,z) | 3 × Int16 code (500000 µm/tick full-scale) |
| 34 | `accel` (x,y,z) | 3 × Int16 code (1000000 µm/tick² full-scale) |
| 40 | `hlc` | UInt64 (high 48 bits ms, low 16 counter) |
| 48 | `classOwner` | UInt32 (`class << 24 \| owner`) |
| 52 | `subIndex` | UInt32 |
| 56 | `rot` | 3 × Int16 swing-twist codes (swing rotation-vector X, swing rotation-vector Z, twist about +Y) |
| 62 | `angVel` (x,y,z) | 3 × Int16 code: a prop's rotation-vector rate, rad/s × 1024 |
| 68 | `tick` | UInt64: a prop's tick, 0 when the sender does not stamp it |
| 76 | reserved | the prop payload's other 22 bytes: written as 0, ignored on read |

`rot` keeps the fixed swing-twist codec (`domain/rot/HidamaRot.lean`, ported to `net/rot.mjs`:
`codesToBasis`/`basisToCodes`, which pivot on the canonical orthonormal 3×3 matrix — the quaternion
is derived from it only for the makima and Babylon rendering); no euler/Tait-Bryan angles are used.
`angVel` is a rotation-vector rate
in the spare `payload` region (bytes 62–67). The viewer predicts orientation with Godot's
`Animation::spherical_makima_interpolate_in_time` in whole numbers: contract-entity-packet's
`EntityPacket/PredictRot.lean`, emitted as BigInt JavaScript (`net/entity_predict_rot.mjs`) and as C
for the authority, so both compute the same codes. It takes the newest four `rot` samples and the
ticks between them, and a spacing of 0 marks a sample the track does not have yet. Quaternions are fixed
point, CORDIC gives the angles, and the tangent is the position predictor's `tang()`. No float predictor
runs on the page. A cube another player holds keeps its last orientation between samples instead: the
authority keeps the last pushed codes between pushes, so extrapolating the jump at a push would
overshoot. The float port of the same makima in `net/rot.mjs` is only the reference that
`net/rotation-gate.mjs` measures the kernel against: within 2 codes at lags up to 16.
contract-entity-packet's `EntityPacket/PropPayload.lean` lays out a prop's payload, `angVel` and the
tick, and emits `net/entity_prop_payload.mjs`. The page's codec reads and writes a prop's payload only
through it, and reads no angular velocity or tick from another class's payload.

The page finds an island's owner through discovery. `disc` names a `/cert-hash` URL (the page's server host by default, injected at publish),
and `/owner?zone=N` on the same origin names the owner's `host:port:hashPort`. The page opens
WebTransport to `https://host:port/zone`, pinned with the hash from `host:hashPort/cert-hash`, which it
asks in the scheme of `disc`: plain http in the lab, https in production. A page with no session starts its
next attempt `RECONNECT_INTERVAL_MS` (500 ms, plus up to 25% jitter) after the last one fails, and never
backs off. Once discovery names a new owner, the page reaches it one interval after the attempt in
flight fails. That attempt fails within milliseconds at a closed port, and takes about 9 s when
discovery and the old owner's host do not answer. `?route=0` skips `/owner` and keeps the page on `gw`.

Authority requests are a 13-byte datagram: `action` (`GRAB=0 TAKE=1 STATE=2 RELEASE=3`) then `zone`,
`gid`, `player` as big-endian UInt32. The reply is the `outcome` (`COMMITTED=0 DENIED=1 CONFLICT=2
ERR=3`) and the `gid`. The client reconciles the STATE feed against its prediction: the owning
`fdbserver` is truth, the predictor fills the gaps between snapshots.

A STATE packet's `subIndex` is its island's zone, and gids repeat across islands, so the client keys
every cube by (zone, gid). A request names its cube's island. A reply names no island, so the client
pairs it with the island and action of the oldest open request for that gid.

A prop's STATE frame carries the island tick of its pose, and 0 is the island's first tick. The client
keeps the newest tick it took for each (zone, gid) and drops a frame with a lower one, so a frame that
arrives late or twice never moves a cube back, even in free flight, where the clock does not move. A
reconnect forgets every cube's tick, and an island that takes a lower epoch (see the heartbeats below)
forgets its cubes' ticks, because its ticks started again too. Frames with the same tick, as all are
from a netphysd that does not stamp the tick, are ordered by the cube's clock, the `hlc` that netphysd
bumps on every committed GRAB, TAKE, push and RELEASE: a frame whose clock is behind is dropped. A
RESET restarts the clocks, so a run of older clocks starts a new epoch once it is `STALE_RUN_LIMIT`
(8) frames long and has lasted `RESTART_AFTER_MS` (250 ms). Frames reordered across a push land within
the path's jitter of each other, or as one burst after a stall, and a reset sends frames for at least
781 ms while its cubes settle, so neither is taken for the other. Other viewers see a RESET up to
250 ms late. Once netphysd stamps the tick, an older clock at a newer tick will mark a RESET at once
and retire the rule.

The page dead-reckons a cube at most `PREDICTION_HORIZON_TICKS` (20) past its last sample, then holds
it. `net/feed-view.mjs` draws the cube at the pose its last sample predicts, plus corrections that
fade (`net/blend.mjs`). When a sample arrives, its correction is the prediction's own error: the
previous sample's pose minus the new one's, both for that instant, so the cube stays where it was
drawn and a moving cube is never held back. Each correction fades out over 150 ms by the clock, the
turn with the position, so it looks the same at any frame rate; a sample that needs no correction
leaves the ones still fading as they were. The cube jumps instead when it would be drawn more than
0.5 m from its sample, or when its clock restarted (a RESET). The error is held to the predictive BVH
ghost bound, `ghostBound(|v|, A_half, δ_fail)` on each axis, at the speed the page was predicting
with. `A_half` is gravity's, and δ_fail is 6 ticks unless `?delta_fail_ticks=` gives the lab's. An
error over the bound counts as a snap, so a cube at rest that a contact launches counts as one, and a
cube that stops dead does not. The first reveal, a cube the page hands back after its own hold, and
the first sample after a reconnect count no correction. `get_space` and the probe's `freezeMeter()`
report each island's corrections, snaps, resets and largest error against its bound. Keeping the
turn continuous costs one BigInt rotation prediction per sample of a turning cube, about 100 µs in
node, so 64 tumbling cubes take about 5 ms more a frame than drawing them did. If a Quest cannot
afford that, fade the turn from the last drawn turn instead: the turn then lags about 30 to 40 ms
behind, as it did under the old per-frame slerp.

The page tells the authority's datagrams apart by exact size, then by class byte (byte 51, the top
of `classOwner`). A 100-byte datagram is an EntityPacket. If its class is `command` (128) and its
`subIndex` is `0x00240001` (type 1, a 36-byte data run), it is a node's heartbeat. Any other command,
or an unlisted class byte, reaches no handler, because a command reuses the pose bytes as data. Any
other class is STATE. A 5-byte datagram is a reply, and a datagram of any other size reaches no
handler.

A node sends a heartbeat for each island it hosts every 125 ms: the zone, the node, the lease epoch
and the tick. `net/authority-gaps.mjs` reads them. Trust is per island: the highest epoch wins, and a
lower epoch from another node comes from a fenced node, so it neither takes the island nor keeps it out
of a gap. A node never fences itself, so a lower epoch from the node the island trusts means that its
epochs started again (a new cluster, or a restart without a lease), and the island takes it at once.
Under a lease a fenced node stops beating, so another node's lower epochs that keep coming for 375 ms,
with no heartbeat taken for the island between them, also mean the epochs started again, and they take
the island, even while its old node beats for its other islands. The timer is per node: an island is in an
authority gap once the node it trusts has sent no heartbeat for 375 ms, so a heartbeat for any of the
node's islands keeps all of them out of a gap. One lost heartbeat is no gap, and an island that never
sends one never shows a gap. A dropped session does not reset the timer, so a gap across a reconnect
is measured whole. During a gap the page keeps predicting, and the status line names the island.
The page does not read the tick or the durable tick: without a lease the tick restarts with the
node, and the durable tick is only the tick whose commit was tried.

netphysd keeps a hold until a RELEASE commits, so every grab and release goes through
`net/holds.mjs`. It sends RELEASE whenever the page lets go of a cube: when a GRAB is not COMMITTED
or gets no reply in time, when a COMMITTED arrives after the page gave up, when a RELEASE gets no
reply (up to 3 more times), after a dropped session comes back, and on `pagehide`. Pairing a reply
with the oldest open request can name the wrong action after a lost datagram, or after a reply later
than `REPLY_TIMEOUT_MS`, so the cube's state decides: any COMMITTED confirms an open grab, and a later
GRAB reply that is not COMMITTED takes it back. A grab resolves with what Holds decided (COMMITTED,
the outcome it let the grab go with, or `NO_REPLY`), and the WebMCP `grab_cube` tool reports that, so
the tool never contradicts what the page shows. Requests on their own reliable streams will end the
pairing. If every RELEASE is lost, only a hold lease on the server can free the cube.

A held cube's pose goes up only when the authority's prediction of it is wrong
(`net/held-cube-prediction.mjs`). Between pushes the authority dead-reckons the hold with the same
integer predictor over per-tick velocity samples, and holds the last rotation codes. The page keeps
the same model. It pushes right after the GRAB commits, because the authority denies a push before
that and resets the hold to its own pose at rest when it commits. After that it pushes when the true
position leaves the prediction by more than `POSITION_EPSILON_UM` (1 mm), when a rotation code leaves
the last pushed one by more than `ROTATION_EPSILON_CODES` (about 0.3°), and at least every
`KEYFRAME_INTERVAL_MS` (250 ms) for late joiners and the hold lease. When the page lets go of a hold
the authority accepted, it pushes the last pose, with the throw's velocity, before RELEASE.

A push is the hand at the start of a tick, the instant the prediction and the authority's sample are
for. The page samples the hand once per frame, anywhere inside a tick, so it moves the position back
along the hand's velocity to the tick's start, by less than one tick. Without that, the frame's phase
alone is up to 7.8 mm at 0.5 m/s. A cube held still or moving at a steady velocity then sends a
keyframe every 250 ms, 4 pushes a second instead of 64; the gates check this at 60 and 120 frames a
second. A hand that speeds up, slows down or turns pushes more often, because the authority keeps the
last pushed velocity between pushes. A push carries that tick at bytes 68–75, counted from 1 at page
load, because 0 means a push without a tick. With it the authority can order a session's pushes and
space them in ticks; netphysd does not read it yet.

To keep the browser's send queue short, a held cube's pose goes up at most once per frame and once per
tick, and only the newest pose (`net/pose-pacer.mjs`). Where the browser has `outgoingMaxAge`, the
session sets it to `DATAGRAM_MAX_AGE_MS` (three ticks), so a datagram the browser could not send in
time is dropped rather than delaying the ones behind it. Requests share that queue. A GRAB is not
sent again: a dropped GRAB is let go after `REPLY_TIMEOUT_MS` and released, and a dropped RELEASE is
sent again.

## Rendering and input

The Godot client (`godot/cube_sandbox/`) draws every island the session receives, each cube at its
wire position: `posUm` is absolute in the canonical frame. It renders with Forward+ on Vulkan, on one
Windows build (`flake.nix`). A mouse press on a cube sends GRAB; the hand moves on a plane through the
grabbed point that faces the camera, so a grab moves nothing; while the island holds the cube for this
player the client pushes its pose every tick, and on release it sends the last pose and then RELEASE
(`cube_hold.gd`). PCVR through OpenXR is the next input path.

## Where the pieces are

- **Client**: this repository's `godot/` project. `entity_packet.gd` is the wire codec, `cube_feed.gd`
  routes datagrams to the cubes, `cube_hold.gd` holds a cube, `cube_sandbox_discovery.gd` reads the
  certificate-hash discovery over the engine's `HTTP3Client`, and `cube_sandbox_transport.gd` opens the
  WebTransport session with the engine's `WebTransportPeer` (entities-godot `modules/http3`).
- **Tests**: `godot/tests/cube_sandbox/cube_sandbox_test.gd`, headless on the pinned engine. It reads
  the wire's golden vectors from contract-entity-packet, never a copy.
- **Build and publish**: `flake.nix` exports Windows with the entities-godot release's editor and
  template (pinned by hash) under Proton, writes the server host into the project, and pushes the build
  to itch.io (`ifiregames/hidama`, channel `windows`).
- **Server**: netphysd (hidama-netphysd, built from the datasource-foundationdb fork) and FoundationDB
  run on one Fly machine (`hidama-fly-one-node`).
