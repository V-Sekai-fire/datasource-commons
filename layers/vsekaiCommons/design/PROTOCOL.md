# ABI and wire (v1)

**Status:** Draft · **Contributors:** K. S. Ernest (iFire) Lee; V-Sekai

Everything is little-endian. There are three closed contracts, closed-world throughout: each enumerates
exactly what is valid, an unlisted op, class, or kind is invalid (dropped, rejected, or decoded to nothing),
and every number is append-only (never reused or renumbered). They are:

- The GuestRV ECALL ABI — between guest and host, over the FDB Tuple layer. This is the core contract
  ([CORE.md → The ECALL ABI](CORE.md#the-ecall-abi)), and the gate checks it.
- The entity packet — between authority and client, and between nodes, over QUIC. It is a 100-byte,
  fixed-size, all-integral fabric envelope, specified in Lean as the source of truth in
  `V-Sekai-fire/contract-entity-packet` (`EntityPacket/Codec.lean`, MIT) and golden-tested there; the C,
  Python, and JS codecs (`xr_grid_entity_packet.{h,py}`, `packet_golden*.csv`) are emitted from it.
- The content face — OCI/casync artifacts over HTTP/3 (the geometric op tree rides here too, see
  [GEOMETRY.md](GEOMETRY.md)).

The ABI's working state is FDB Tuple-encoded (`FlowRVStore::encodeTuple`, keys like
`("godot","mainloop",...)`, every read key-ordered). Op and identifier numbers are in
[`core.json`](core.json).

---

## Transport

A client reaches the authority over QUIC, through one wrapper (`cube_sandbox_transport.gd`) that picks a
backend by platform. QUIC carries framing, reliability, ordering, and congestion control; the entity packet
is the fixed payload format on top of it.

### Two paths

- Web: WebTransport over HTTP/3, taken when `OS.has_feature("web")`.
- Native (desktop, standalone headset): picoquic directly (vendored under `contrib/fz/`). The same QUIC runs
  underneath and the same packet stream runs above, so the wrapper branches only on which backend opens the
  connection.

### Certificate pinning

The connection is pin-only: the client fetches the server's certificate hash from `/cert-hash` and pins it
(`serverCertificateHashes` on the web path, the equivalent on picoquic), rather than trusting a CA chain, so
the front door stays zero-install while the authority is still authenticated.

---

## Ticks

- There is one counter for the world, up by 1 every tick. The tick targets 64 Hz, a 15.6 ms budget; because
  the FDB commit dominates it, the running rate is 20 Hz and a physics island measures 30 to 40
  ([CORE.md → The world](CORE.md#the-world), [LOCKSTEP.md](LOCKSTEP.md)).
- A tick commits under the owner-key lease (ABI op 32): it steps, writes changed state, and the commit runs to
  completion before the next tick.
- A silent world or island ticks cheaply. With nothing held, pending, or forced, it does a digest-only lease
  renewal about once a second, and its heartbeat still goes out.
- The island clock stamps each tick with a hybrid logical clock (HLC): a `u64` of 48 bits of milliseconds and
  16 bits of counter (`Hlc.lean`, `IslandClock.lean`). The stamp is monotone across takeover. A node that
  starts to host an island — by claim, merge, replica promotion, resume, or seed restart — reads the island's
  last committed HLC and applies `Hlc.recv` before its first stamp, so no host stamps at or below a committed
  tick whatever its wall clock says. A receiver keeps the newest tick per `(zone, gid)` and drops a frame
  whose tick is strictly lower (forgetting kept ticks on reconnect and on accepting a lower epoch). The
  counter is the island's HLC, not a step count, so the difference of two stamps is not a tick count.

> Important: A tick that runs late is never made up. Each island ticks in turn, waits on its commit, and moves
> on; there is no catch-up pass.

---

## The entity packet

The entity packet is the fixed application message: 100 bytes, all-integral, with no floats on the wire, so
Lean models it exactly and golden-tests the codec without an engine rebuild. There is no version field (this
is a dev stage with no back-compat requirement); the numbers are the contract, append-only, never reused or
renumbered.

### The 100-byte layout

| Bytes | Field         | Type      | Meaning                                                       |
| ----- | ------------- | --------- | ------------------------------------------------------------- |
| 0–3   | `gid`         | u32       | entity id                                                     |
| 4–27  | `pos`         | 3 × Int64 | absolute position, micrometres                                |
| 28–33 | `vel`         | 3 × Int16 | velocity, scaled against `V_MAX_UM_PER_TICK` = 500000 µm/tick |
| 34–39 | `accel`       | 3 × Int16 | acceleration, scaled against `A_MAX` = 2 × V_MAX (µm/tick²)   |
| 40–47 | `hlc`         | u64       | the island clock stamp (48 bits ms + 16 bits counter)         |
| 48–51 | `class_owner` | u32       | top byte = class, low 24 bits = owner                         |
| 52–55 | `sub_index`   | u32       | per-class sub-index                                           |
| 56–61 | `rot`         | 3 × Int16 | orientation, swing-twist (below)                              |
| 62–97 | `payload`     | 36 bytes  | per-class payload (see Prop payload)                          |
| 98–99 | reserved      | 2 bytes   | senders write zero, receivers ignore                          |

### Classes

The class is the top byte of `class_owner`, and it is a closed enumeration: a byte that is not listed is not a
class, and the receiver drops the packet (the Lean proofs show an unlisted byte decodes to nothing). Numbers
are append-only, never reused or renumbered.

| Byte | Class          | What it is                               | `sub_index`          |
| ---- | -------------- | ---------------------------------------- | -------------------- |
| 0    | `unset`        | never a real packet (a zeroed buffer)    | 0                    |
| 1    | `avatar`       | a player's avatar root                   | 0                    |
| 2    | `tracked_part` | head, hands, hips of a player            | the part             |
| 3    | `persona`      | a simulated persona that is not a player | 0                    |
| 4    | `prop`         | a moving thing with a mesh               | the part (0 = whole) |
| 5    | `camera`       | a camera                                 | 0                    |
| 6    | `light`        | a light                                  | 0                    |
| 7    | `node`         | a transform with nothing to draw         | 0                    |
| 128  | `command`      | a command that fits in one packet        | the command type     |

The `command` class reads the packet differently. A command has no pos, vel, accel, or rot, so its data is
bytes 4–39 followed by 56–97 read as one 78-byte run; `sub_index` splits into the command type (low 16 bits)
and the bytes used (high 16 bits); and anything larger goes to the chunk store, with the run holding its
digest.

### Rotation: swing-twist

`rot` is a swing-twist decomposition of the orientation: swing_x and swing_z (a rotation vector in the plane,
`32767` codes per π) plus twist about Y (circular, `65536` codes per 2π, so π and −π share a code). The wire
frame is right-handed, X-right / Y-up / −Z-forward (Godot's). Other engines' coordinate conventions map in by
a signed permutation `Frame`, so an asset authored elsewhere lands in the wire frame without renaming axes by
hand.

### Heartbeat and prop payload

- The island heartbeat is `command` type 1, sent to every session several times a second. Its 78-byte run
  carries `zone` (u32), `owner` (u64, the node holding the lease), `epoch` (u64, the lease fence token),
  `tick` (u64, the island HLC for the tick it is sent for), and `durable_tick` (u64, the last committed tick).
  `class_owner` = `0x80000000`, `sub_index` = `0x00240001`, and every other byte is zero.
- A prop's 36-byte payload holds only what changes each tick: `ang_vel` (3 × Int16 at 62, 1024 codes per
  rad/s) and `tick` (u64 at 68). A mesh and scale do not change each tick and are not in the payload. `tick`
  is the island HLC on an authority STATE frame, and the client's own 64/s tick on a push; both readers drop
  only a strictly lower tick; an unstamped sender writes 0 and is ordered by arrival.

### Golden-tested

`EntityPacket/Codec.lean` names each offset once; the encoder, decoder, and the C, Python, and JS emitters all
read it, and `packet_golden*.csv` (64 known packets as hex) plus `VERIFY.md`'s differentials keep the C codec,
the Python codec, and the engine in agreement. The prediction kernel (`Predict.lean` dead-reckoning Makima
over acked `vel` snapshots; `PredictRot.lean` spherical Makima with CORDIC over `rot`) is a decoder-side
dead-reckoning that does not change the wire: it lets the authority send fewer frames (see
[CORE.md → Capacity and passing](CORE.md#capacity-and-passing)).

---

## The GuestRV ECALL ABI

The guest is an ordinary `rv64imac` ELF. It reads and writes tuple bytes and commits through a closed set of
ECALL ops; an unlisted op is invalid.

### Guest → host

| Op   | Name       | Does                                                                                                                                                                                     |
| ---- | ---------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `30` | `BYTE_SET` | Stage tuple bytes at a key in the guest's working set.                                                                                                                                   |
| `32` | `COMMIT`   | Commit the staged bytes to the one world **under the owner-key lease**. Guarded: a node without the lease cannot commit the key. This is how a build (SCULPT) and a tick become durable. |
| `1`  | `REPORT`   | Report a result to the host (the migration acceptance reports its tick count here).                                                                                                      |
| `93` | `EXIT`     | Exit the guest.                                                                                                                                                                          |

### Host → guest

| Op   | Name        | Returns                                                                                                                            |
| ---- | ----------- | ---------------------------------------------------------------------------------------------------------------------------------- |
| `31` | `BYTE_GET`  | The tuple bytes at a key.                                                                                                          |
| —    | range query | A **key-ordered** range of tuple entries — same bytes in the same order on every node, the precondition for deterministic re-step. |

Keys are tuples, for example `("godot", "mainloop", <entity>, <field>)`; `encodeTuple` fixes the byte layout,
so a fresh interpreter on another node decodes identical bytes and continues bit-identically.

Behaviour is the `logic` basis of the one `loop × keyframes × basis` primitive ([GEOMETRY.md](GEOMETRY.md)).
Its keyframes carry a guest that this ABI runs. The front-ends — a glTF `KHR_interactivity` node-graph, C,
Lean4-MicroC — lower to this one computational IR, not a second behaviour VM. Behaviour is not a content type
of its own: it rides the same primitive, the same commit (op 32), and the same content face as geometry. A
`logic` guest reuses the logic language's `on tick:` tick relation: each tick the host calls it with the pair
`[dt, t]`, where `t` is seconds since start and `dt = 1/64`. The phase clock is the monotone tick number, the
step count, not the HLC, whose stamp difference is not a tick count; the guest recovers the tick number and
computes φ = `frac(tick / period_ticks + p)` in fixed-point ([GEOMETRY.md](GEOMETRY.md)). Two items are open:
how the phase clock advances so a looped entity keeps playing while quiet, a late or skipped tick is not
double-counted, and a re-stepped guest recomputes the same φ — the executed-tick count alone does not do this
(spike 5048) — and the resident tick hypercall is not yet in the op table above. The closed-world discipline
holds.

---

## The content artifact format

The content artifact format is the "share" half of build-and-share, and the transport for geometry and assets.
It is a closed set of artifact kinds; there is no "opcodes are yours" escape hatch, the deliberate inverse of
a protocol that hands callers an open extension range. Content is content-addressed: an artifact is an
OCI/ORAS object whose blobs are casync chunks (SHA-512/256), stored in `FdbChunkStore` and fetched over
HTTP/3. One content face carries assets, the engine image, and motion loops alike.

### Artifact kinds

The kinds are a closed enumeration, append-only:

| Kind     | Holds                                                                                                                                                     |
| -------- | -------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `avatar` | A VRM avatar. Its MToon materials are the baseline; V-Sekai Commons renders it through a PBR-capable cel shader (the SCSS approach) lit by volumetric GI. |
| `scene`  | A world or a region of it — the start state applied as build ops.                                                                                         |
| `build`  | A player-made structure (the committed SCULPT result) — a geometric op tree ([GEOMETRY.md](GEOMETRY.md)) baked to glTF, saved and shareable.              |
| `motion` | A `loop × keyframes × basis` term (see GEOMETRY.md) — animation and, by the same algebra, deformable or sampled geometry.                                 |

Behaviour is not a kind of its own. It is a `logic`-basis term ([GEOMETRY.md](GEOMETRY.md)) inside a `build`
or `motion`, carried like any other blob and pinned by content hash. Player-authored logic needs no
source-repo release.

The guest is an inline content-addressed blob in the `build` or `motion` artifact, and the `logic` term holds
its SHA-512/256 digest. No `guest` kind is added, since the closed-kinds rule forbids it, and casync
deduplicates a guest shared across builds regardless of packaging.

### Fetching and dedup

An artifact is pulled the way any OCI object is: its manifest, then the blobs the client is missing. A blob is
casync content-addressed, cut into chunks keyed by SHA-512/256, so a chunk the client already holds is never
fetched twice and a changed build re-sends only its changed chunks. `FdbChunkStore` holds the chunks in FDB,
and the transfer is over HTTP/3. casync's pure parts (chunker, index, hash) live in
`contrib/fz/src/casync/casync_index.h`, so a tool can check them independently.

### The motion loop

Geometry and animation share one algebra, `loop × keyframes × basis` ([GEOMETRY.md](GEOMETRY.md)). A quiet
entity ships no per-tick state (viewers extrapolate from its last keyframe through the prediction kernel), and
a keyframe is committed only on a delta, so the content is `O(delta)`, the temporal analogue of casync's
spatial chunking. A motion or geometry blob ships only when its extrapolation satisfies the vis-check
bit-exactly ([CORE.md → What every player sees](CORE.md#what-every-player-sees)).

---

## Changelog

- v1 (Draft) — 2026-12-15: initial draft. Three closed contracts (GuestRV ECALL ABI, the entity packet, the
  content face); the entity packet tracks `V-Sekai-fire/contract-entity-packet`.
