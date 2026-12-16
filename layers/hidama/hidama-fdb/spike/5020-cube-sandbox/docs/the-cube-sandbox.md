# The cube sandbox

> A networked-physics cube sandbox you enter in VR from a browser. The client is Babylon.js + WebXR;
> the authoritative physics and the website itself live in
> [hidama](https://github.com/V-Sekai-fire/hidama-fdb) — a strong-consistency relational-logic store
> on FoundationDB — reached over HTTP/3. Builds on hidama's
> [edge & transport](https://github.com/V-Sekai-fire/hidama-fdb/blob/main/docs/design/edge-transport.md)
> design and the 100-byte `contract-entity-packet` wire format.

## Decisions

- **The website is in the store.** `fdbserver` speaks HTTP/3 (hidama's edge), so the static site is
  served by the same process that owns the data — no CDN, no reverse proxy, no container filesystem.
  The assets are FoundationDB values; the `fdbserver` GET handler reads and streams them. The store is
  the web server.
- **Assets are chunked, path-keyed tuples.** Each asset is stored under `("web", <path>, <chunk>)` →
  up to 64 KB of raw bytes, because a FoundationDB value is capped at 100 KB and the Babylon runtime is
  ~7 MB. The GET handler range-reads a path's chunks: the tuple's terminated string element makes the
  range exact (`/index.html` never catches `/index.htmlx`), and the integer chunk index sorts ascending,
  so read order is concatenation order. Content-type is inferred from the path extension; the value
  carries no metadata.
- **Authority is the store's, not the client's.** Grab, take and release are opcodes the client sends
  over WebTransport; the owning `fdbserver` applies each in one strict-serializable guarded commit (the
  FlowRV referee), so two clients contending for a cube serialize to exactly one winner and the world
  never forks. The client predicts; the commit decides.
- **The wire is 100 integral bytes.** State rides the fixed EntityPacket — position in micrometres,
  velocity and acceleration as Int16 codes, a swing-twist rotation, a hybrid logical clock — all
  little-endian, no floats on the wire. The client decodes it and dead-reckons between snapshots.
- **Prediction is exact and shared.** Both ends compute the same displacement with integer Makima
  dead-reckoning (modified-Akima over the velocity samples), every rounding written down, so the
  client's predicted position and the committed authority agree to the micrometre.
- **One runtime, entered in VR.** The client is a single static page: Babylon.js renders the cubes,
  WebXR puts you in immersive-VR with controller grab/throw, and it runs on the headset's own browser —
  no PC streaming.

## The site in FoundationDB

The packaging tool (`tools/pack-web-assets.py`) walks the built site and writes each file into the
store; the GET handler serves it back. One asset, keyed by request path, split into ordered chunks:

| Key | Value |
|-----|-------|
| `("web", "/index.html", 0)` | first ≤64 KB of `index.html` |
| `("web", "/index.html", 1)` | next ≤64 KB (only if larger) |
| `("web", "/net/predict.mjs", 0)` | the whole small module (one chunk) |

A request for `/p` serves the ordered concatenation of the range `("web", "/p", *)`. Content-Length is
the sum of the chunk lengths — known from the range read before the first byte, so the handler streams
each chunk to the response as it arrives rather than buffering the whole asset. 64 KB is chosen over a
smaller size because a range read batches regardless and 64 KB maps to one stream write; it stays under
the 100 KB value limit, and one asset fits in one transaction (under the 10 MB limit). Writing a path
first clears its existing `("web", path, *)` range, so re-packing is idempotent.

## The wire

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

## Rendering and VR

Babylon.js draws the cubes posed from the decoded state each frame. It draws every island the
session receives, each cube at its wire position: `posUm` is absolute in the canonical frame, and the
only change the page makes is the right-to-left-handed flip. The guest builds every island at the sim
origin today, so in a multi-island lab the islands overlap until the guest places each island at its
own position. WebXR (`navigator.xr`
immersive-VR, local-floor reference space) enters VR on the headset's own browser; controller
squeeze/trigger grab and throw map to the authority opcodes, with velocity taken from the controller
delta. A desktop pointer-drag is the non-VR fallback. Its velocity comes from the pointer moves
(`net/pointer-velocity.mjs`), and is zero once no move has come for `POINTER_STILL_MS` (50 ms), so a
cube dragged, stopped and released is not thrown. The drag starts from where the pointer meets the
drag plane, so the cube's jump onto the plane is not taken for a throw. Every grab starts at rest, so a
hold never carries the velocity of the hold before it. The look follows the
[contract-design-chibifire](https://github.com/V-Sekai-fire/contract-design-chibifire) tokens
(`tokens.css`, Observatory scheme).

Every drawn cube casts a capsule shadow on the ground and on the other cubes (`net/capsule-shadow.mjs`).
The page fits a capsule to each cube: the tapered capsule of Godot PR 116707, with a top radius, a
bottom radius and a mid height. A cube is the same at both ends, so its two radii are equal. A capsule
with equal radii occludes as one ellipsoid, a sphere scaled along the capsule's axis. A tapered capsule
occludes as a row of spheres whose radii follow the taper. Each occluder darkens two terms at a receiver
point. The ambient term is the share of the cosine-weighted hemisphere that the sphere covers, a closed
form: the cosine to the sphere times the square of the sine of its angular radius. It has no fixed
reach. It is cut to 0 only where it is less than `AMBIENT_LEAST_OCCLUSION` (1/255, one step of an
8-bit color), which is at most `AMBIENT_REACH_RADII` (the square root of 255, about 16) radii from the
centre. So a held cube darkens the sky light below it at any height: at 1.2 m a cube hides about 0.7% of
the sky, which is less than one 8-bit step of the final color. The sky shadow is never darker than
`SKY_MINIMUM_VISIBILITY` (0.25). The direct term is the share of a cone toward the sun that the sphere covers. The cone's
half-angle is half the sun's source angle (`SUN_SOURCE_ANGLE_DEGREES`, 8), so the penumbra widens as the
gap from caster to receiver grows. That share comes from a table, `net/cone-occlusion-table.mjs`, which
`net/cone-occlusion-table-generator.mjs` writes with a fixed quadrature, one slice per cone angle. An
ellipsoid is tested in the space where it is a sphere: the cone's direction is squashed with it, and
its angle is kept. The visibilities of the occluders multiply.

The terms are drawn into a target with a quarter of the screen's pixels, half as wide and half as
high, and the materials of the ground and the cubes read it back with a plain bilinear upscale. The
target is cut into tiles of 8 pixels, and each tile has two lists, one for the ground and one for the
cubes. The ground list holds the occluders whose regions on the ground meet the box around the tile's
ground. The cube list holds the occluders that can darken a cube face that the camera sees in the tile:
the sky shadow is bounded on each flat face by the occluder's height over it, as on the ground. A pixel
evaluates only its own list. The target draws the ground last, so the depth test leaves it unshaded
under a cube. The target draws again only when the view, the light or an occluder changes. Up to 32
occluders are drawn, the nearest to the camera (`OCCLUDER_CAP`). A cube never shadows itself.
Each camera that draws the scene has its own target, tiles and occluders: the page's camera, and in
immersive VR each eye, with the eye's own off-centre projection. A camera with eyes draws nothing
itself. There is no shadow mesh to pick or to cast a shadow.

Every held cube shows who holds it: an outline of the cube and a tag above it, both in the holder's
color. The tag says "you" for this page's player, and for any other player the hex id that the
status line shows. The color is the house's `--measure-*` token at place `id mod 9`, in hue order. It
depends on the id alone, and these tokens have one value in every scheme, so every page shows a
player in the same color. Two players can share a color, so the word tells them apart. The holder
colors reach 3:1 on the tag's card in all three schemes, but not 4.5:1, so the word is ink on the
card and the color is the ring and the dot. They are lightness 0.62, and at least 0.08 in OKLab from
the cube bodies' part-mask colors. The page marks its own hold from the hand, because the feed names
a grab only after it commits and still names the page until its RELEASE commits. It marks every
other cube from the holder that its newest frame names, so a mark goes when the frames return to
owner 0: after a RELEASE, or when netphysd releases a hold that lapsed. A frozen scene shows no
marks. The tags are HTML over the canvas and take no pointer events, so the mouse still grabs
through Babylon's pick. Inside an immersive VR session only the outline shows. `get_space` gives
each cube's `holderId` beside `heldBy`.

## Where the pieces are

- **Client** — this repository: `index.html`, `tokens.css`, `net/*.mjs`.
- **Codec + predictor** — `net/entity-packet.mjs` and `net/predict.mjs`, ports of hidama's
  `spec/Hidama/EntityPacket.lean` and `EntityPacket/Predict.lean`; `net/selftest.mjs` checks them
  offline (the spec vectors, a round-trip, predictor odd-symmetry). `net/space-view.mjs` checks that
  requests and replies name their island, and `net/datagram-gate.mjs` that each datagram reaches its
  handler, or none.
- **Bad internet** — `net/bad-internet-gate.mjs` drives a held cube's loop over seeded paths that
  lose, copy, jitter and stall datagrams. It holds netphysd's wire to the bounds that the island tick,
  the push's tick and the hand's velocity in frames will remove, and its flights with the island tick
  check that the page never moves a thrown cube back. `net/ghost-bound.mjs` ports the
  PredictiveBvh ghost bound, and `net/correction-gate.mjs` checks the corrections drawn within it.
- **Rotation predictor** — `net/entity_predict_rot.mjs` and `net/predict_rot_golden.csv`, emitted by
  contract-entity-packet and copied unchanged (2f942af). Update them by copying again, never by
  editing; `net/rotation-gate.mjs` holds the copy to the golden rows.
- **Island heartbeat** — `net/entity_heartbeat.mjs` and `net/heartbeat_golden.csv`, emitted by
  contract-entity-packet and copied unchanged (85641ab). Update them by copying again, never by
  editing; `net/heartbeat-gate.mjs` holds the copy to the golden rows and checks the authority gaps
  of `net/authority-gaps.mjs`.
- **Prop payload** — `net/entity_prop_payload.mjs` and `net/prop_payload_golden.csv`, emitted by
  contract-entity-packet and copied unchanged (59b7c41). Update them by copying again, never by
  editing; `net/tick-gate.mjs` holds the copy to the golden rows and checks the frames ordered by
  tick, the forgotten ticks and the push's tick. `net/prop-payload-gate.mjs` checks that the page's
  codec reads and writes a prop's payload only through the copy.
- **Capsule shadows** — `net/capsule-shadow.mjs` fits occluders to each cube, lists each tile's
  occluders, draws the quarter-resolution target and holds its shaders.
  `net/cone-occlusion-table-generator.mjs` writes the cone table. `net/capsule-shadow-gate.mjs` runs
  the shader's own occlusion text in node. It checks a sphere on and off the cone's axis, a taper, an
  ellipsoid, the direct cone toward the sun, the penumbra against distance, the ambient closed form (also
  1.2 m under a held cube) and its 1/255 reach, the table against the generator and the closed-form
  limits, the cap, and no shadow of a cube on itself. Over a fixed scene and the page's camera, and
  again with an off-centre frustum, it checks that each tile's lists hold every occluder that darkens a
  ground point or a point on a cube face, and that a screen pixel evaluates at most 0.25 occluders on
  average. In the null engine of the page's scene library (`SCENE_LIBRARY_SCRIPT`), it gives the
  library's XR camera two eyes from a stand-in session and checks that each eye draws its own target,
  with its own frustum and the ground last, and that each eye's receivers read only that target.
- **Probe** — `net/probe.mjs` puts a read-only `globalThis.cubeSandbox` on the page for tests and
  the lab's per-island counts: `islandAuthority()` is the heartbeat report of each island and
  `freezeMeter()` its corrections. `net/probe-gate.mjs` holds its shape.
- **Holder mark** — `net/holder-mark.mjs` gives the label and the color of a holder, and the marks
  for the current holds. `net/holder-mark-gate.mjs` checks them with STATE frames through the real
  feed, and checks the holder colors against `tokens.css` in all three schemes.
- **Packaging** — `tools/pack-web-assets.py` writes the site into FDB under `("web", …)`.
- **Server** — the `fdbserver` HTTP/3 GET handler and the WebTransport authority path live in hidama
  (its edge-transport design and the fdbserver data-plane work); the FDB cluster, OpenBao and the fork
  `fdbserver` run on one Fly machine.
