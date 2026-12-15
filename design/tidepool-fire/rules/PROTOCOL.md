# Wire protocol (v1)

Little-endian everywhere. Every game message ("frame") in both directions is:

```
u16 len      bytes after this field (opcode + payload), 1..=65535
u8  opcode
...payload
```

Primitive types: `u8 i8 u16 u32 u64` integers, `f32 f64` IEEE-754 floats, `str` = `u8 n` + `n` bytes of UTF-8.

- **Opcodes `< 0xA0`** are the **core contract** ([CORE.md](CORE.md)) that every entry must speak and that `tide-bot` load-tests and referees.
- **Opcodes `0xA0–0xFF`** in both directions are **game extensions**. `tide-bot` ignores them; your client and server can use them for anything your game adds.

A server must drop a client that sends a malformed core frame (unknown opcode below `0xA0`, short payload, trailing bytes, zero length). Our reference server also drops clients that send more than 256 packets or 256 KB per tick (extensions included), never send `HELLO` within 5 s, or whose unsent reliable backlog exceeds 512 KB.

---

## UDP transport

All official benchmark runs use **UDP** on ports **7000–7015** (each client picks one port and stays on it). The reference implementation is [`crates/common/src/udp.rs`](../crates/common/src/udp.rs) (wire format + client side) and [`crates/server/src/udp.rs`](../crates/server/src/udp.rs) (server side).

### Two lanes

- **Unreliable lane:** `STATE` (`0x82`) and `TICK_END` (`0x87`). Sent once, never resent; the next tick replaces a lost one.
- **Reliable lane:** every other frame (`HELLO`, `MOVE`, `USE`, `LAYER`, `WELCOME`, `LEAVE`, `INFO`, `RESULT`, `HOTSPOT`, `REJECT`, and extension messages). Grouped into numbered messages of whole frames (at most `REL_MAX = 1,300` bytes each), resent until acknowledged, and delivered in order.

Within a tick, a client reassembles frames in order: **reliable frames, then `STATE`, then `TICK_END`**.

### Datagram layout

All datagrams are little-endian, at most **`DGRAM_MAX = 1,400` bytes**, and begin with a 1-byte `kind`:

| kind | Name | Body | Notes |
|---|---|---|---|
| `1` | `HELLO` | `u64 nonce`, zero-padded to ≥ **32 bytes** (`HELLO_MIN`) | Client → server. Server must answer with fewer bytes than `HELLO` and allocate no session state yet. |
| `2` | `CHALLENGE` | `u64 nonce, u64 cookie` (17 bytes total) | Server → client. Stateless address-verification cookie bound to client IP/port. |
| `3` | `CONNECT` | `u64 nonce, u64 cookie` (17 bytes total) | Client → server. Server validates cookie and creates session. |
| `4` | `ACCEPT` | `u64 nonce, u32 session` (13 bytes total) | Server → client. Assigns `session` id for subsequent `DATA`/`BYE` datagrams. |
| `5` | `DATA` | `u32 session, u32 ack, u32 tick, u32 rel_next, u8 seg, u8 nseg, u16 nrel`, then `nrel` × (`u32 seq, u16 len, bytes`), then unreliable frames to end | Bidirectional. Fixed header is **21 bytes** (`DATA_HDR`). Sequence numbers start at `1`. |
| `6` | `BYE` | `u32 session` (5 bytes total) | Graceful disconnect. |

### `DATA` field semantics

- **`ack`**: the next reliable sequence number the sender expects from its peer (everything `< ack` has arrived).
- **`rel_next`**: the sender's own next reliable sequence number (everything `< rel_next` has been sent at least once), so the receiver can detect missing reliable messages even if the datagram carrying them was lost.
- **`tick`**: server tick number (`0` from client).
- **`seg`, `nseg`**: a server's datagrams for one tick are numbered `seg = 0..nseg` (with `nseg` at byte offset `18`). Because the network may reorder datagrams, clients buffer a tick's snapshot until all `nseg` parts arrive (or a newer tick arrives), then release them in order. **Every server `DATA` datagram counts as a segment of the tick it names**, and the first one a client sees for a tick fixes that tick's `nseg`. So a datagram you send outside a tick's snapshot (an immediate ack, a resend, a reliable frame between ticks) must name a tick whose snapshot you've **already sent in full** (the last one, or `0` before the first) and carry **no unreliable frames**. Stamping it with the tick you're about to send makes clients release that tick early and drop its real `STATE` and `TICK_END` as stale. (Tidepool sends only once per tick, inside the snapshot, so it never meets this.)
- **Zero padding**: a `DATA` datagram's unreliable tail may end in zero bytes (a frame `len == 0` terminates parsing), allowing equal-size segments for UDP GSO.
- **Keepalive & timeouts**: clients ack at least every **100 ms** when needed, resend unacked reliable messages after **250 ms**, and send at least one datagram per **1 s** (an empty `DATA` is valid). Sessions time out after **5 s** of silence.
- **Packet loss is real**: on the official AWS box, roughly 2 datagrams in a million vanish silently. Servers must resend unacked reliable messages cleanly without failing bot checks.

---

## Ticks

- **One counter for the whole server.** It starts at `0` when the server starts and goes up by 1 every tick (50 ms, 20 Hz). Every port and every player sees the same counter.
- **It must start at 0.** The hotspot path is indexed by it (period *k* covers ticks `[1200k, 1200(k+1))`, [CORE.md](CORE.md#the-hotspot-path)), so a counter that starts anywhere else puts the hotspot in the wrong place for the bots.
- **Everything a tick sends carries that tick's number:** `STATE`, `LEAVE`, `HOTSPOT`, `TICK_END`, and the `tick` field of the UDP `DATA` header. `WELCOME.tick` is the tick the player joined on.
- **Per player, per tick T:** that tick's reliable frames, then the `STATE` records for T, then `TICK_END(T)`. Positions in both are after tick T's movement. `TICK_END` ticks only go up (a tick lost on the unreliable lane is simply skipped).
- **The bots only count a `STATE` record for the tick its `TICK_END` closes.** A record labelled with another tick (for example T−1 because it was built before the tick counter moved), or arriving after `TICK_END(T)`, isn't an error, but it counts as a visibility miss.

---

## Core frames (`< 0xA0`)

See [CORE.md](CORE.md) for the exact game semantics and bot verification rules.

### Client → server (core)

| Op | Name | Payload | Rules |
|---|---|---|---|
| `0x01` | `HELLO` | `str name` | First message. Characters outside ASCII letters, digits, space, `_ - .` are stripped; if empty or > 16 bytes, server picks a name. |
| `0x02` | `MOVE` | `u32 seq, f32 dx, f32 dy` | Direction vector (normalized by server; `0,0` = stop). Stays in effect until next `MOVE`. |
| `0x03` | `USE` | `u32 seq` | Generic server-decided action rolled from [`data/core.json`](../data/core.json). At most once per second (20 ticks); earlier → `REJECT(0x03, 15)`. |
| `0x04` | `LAYER` | `u32 seq, u8 layer` | Switch to terrain layer `layer` ([CORE.md → Terrain](CORE.md#terrain)). Valid if `layer < 4`, the player's current cell allows it, and the layer is free or this player has unlocked it (the current layer again is a no-op); applied when read, before that tick's movement. Cell doesn't allow it (or `layer >= 4`) → `REJECT(0x04, 16)`; allowed here but locked → `REJECT(0x04, 17)`; both → `16`. |

### Server → client (core)

| Op | Name | Payload | Notes |
|---|---|---|---|
| `0x81` | `WELCOME` | `u32 playerId, u32 tick, f32 x, f32 y, str name` | First reliable frame to a new player. |
| `0x82` | `STATE` | `u32 tick, u16 n, n × (u32 id, f32 x, f32 y, u8 flags)` | **13-byte records** (`STATE_RECORD = 13`). Must split to fit inside 1,400-byte UDP datagrams. `flags` byte is game-defined. |
| `0x83` | `LEAVE` | `u32 tick, u16 n, n × u32 id` | Players leaving view (> 155 units). Must split to fit inside 1,400-byte UDP datagrams. |
| `0x84` | `INFO` | `u32 id, str name` | Sent when a player enters view, before their first `STATE` record. |
| `0x85` | `RESULT` | `u32 seq, u16 outcome, u64 balance` | Answer to `USE` within 2 ticks (`outcome` index into `data/core.json`, cumulative `balance`). |
| `0x86` | `HOTSPOT` | `u32 tick, f32 x, f32 y, f32 radius` | Sent on join and whenever the hotspot moves (every 1,200 ticks / 60 s). |
| `0x87` | `TICK_END` | `u32 tick, u32 lastMoveSeq, f32 x, f32 y, u8 flags, u8 layer` | Sent to every player, every tick, as the last frame of the tick. `layer` = the player's terrain layer after this tick (always `0` with no terrain map). |
| `0x88` | `REJECT` | `u8 opcode, u8 reason` | Sent when a client message breaks a rule (core reasons: `15` for `USE` before cooldown, `16` for a `LAYER` the current cell doesn't allow, `17` for a locked `LAYER` this player hasn't unlocked). |

---

## Tidepool extension frames (`0xA0–0xFF`, reference game only)

Everything below is specific to **Tidepool** (our reference fishing MMO) and is **not** required for other entries. Game data lives in [`data/game_data.json`](../data/game_data.json), formulas in [`crates/common/src/rules.rs`](../crates/common/src/rules.rs), terrain geometry in [`crates/common/src/terrain.rs`](../crates/common/src/terrain.rs) (its core terrain map is [`data/tidepool_terrain.txt`](../data/tidepool_terrain.txt): `1` land and piers, `F` docks, `E` shore water, `C` nearshore, `8` offshore; layer `0` on foot, `1` the free skiff, `2` the bay boat, `3` the offshore boat; header `free 3`, `hotspot 2`), and the deterministic 60 Hz fight sim in [`crates/common/src/sim.rs`](../crates/common/src/sim.rs) (JS port: [`web/sim.js`](../web/sim.js)).

### Client → server (Tidepool extensions)

| Op | Name | Payload | Notes |
|---|---|---|---|
| `0xA1` | `CAST` | `f32 x, f32 y` | Must be stopped, idle, cooler not full, target within 80 units, open water, zone ≤ your boat's level while you're in it (shore water on foot or in the free skiff). |
| `0xA2` | `HOOK` | *(empty)* | During `WAITING` = spooked. During `BITING` within window = fight starts. Late = `MISSED`. |
| `0xA3` | `FIGHT_END` | `u16 n, n × u16 toggleTick` | Strictly increasing 60 Hz sim ticks where button changed (`n ≤ 7200`). |
| `0xA4` | `SELL` | *(empty)* | Within 60 units of a town fish house (same for `BUY_BOAT` and `OPEN_BOX`). |
| `0xA5` | `BUY_BOAT` | `u8 level` | Next level only (`1` bay boat, then `2` offshore boat). |
| `0xA6` | `OPEN_BOX` | `u8 tier` | `0` Tackle, `1` Bay, `2` Offshore. No unpicked box pending. |
| `0xA7` | `PICK` | `u8 index` | Keep card `0`, `1`, or `2` from pending box. |
| `0xA8` | `CHAT` | `str text` | 1–120 bytes, no control chars, at most 1 per 2 s (40 ticks). |

### Server → client (Tidepool extensions)

| Op | Name | Payload |
|---|---|---|
| `0xA1` | `FISH` | `u8 type` + subtype payload below (only to you) |
| `0xA2` | `WALLET` | wallet state + kind payload below (only to you) |
| `0xA3` | `CHAT` | `u32 fromId, str text` (to everyone within 150 units of speaker, including speaker) |
| `0xA4` | `FEED` | `u8 type, u32 playerId, str name, u16 species, u32 weightHundredths, u8 band, u8 extra` (global) |
| `0xA5` | `WORLD` | `u32 tick, u8 n, n × [u8 zone, f32 x, f32 y, f32 radius, u32 endTick], 1024 × u8 density` |
| `0xA6` | `BOBBERS` | `u32 tick, u16 n, n × (u32 id, i8 dx, i8 dy)` (bobber offsets for visible casting/fighting players) |

**Tidepool `flags` byte (in `STATE` and `TICK_END`):** bits `0–1` vessel (`0` on foot, `1` bay boat or the free skiff, `2` offshore boat; a player on layer 1 shows their best boat), bits `2–4` activity (`0` idle, `1` waiting, `2` biting, `3` fighting).

**Boats in Tidepool** are core layer 1: walk onto a fish house dock and send `LAYER 1` to launch (everyone has a free skiff), `LAYER 0` on a dock to go ashore, which also sells your catch (`WALLET` kind `1`). Water is a wall on foot and the beach is a wall in a boat.

### `FISH` subtypes (`0xA1`)

| type | Name | Payload |
|---|---|---|
| `1` | `CAST_OK` | `f32 bx, f32 by, u8 zone, u8 inFrenzy` |
| `2` | `NIBBLE` | *(empty)* (0–2 fake-outs before the bite) |
| `3` | `BITE` | `u16 windowMs` |
| `4` | `FIGHT` | `u32 seed, u8 style, f64 h, f64 fill, f64 drain, f64 sc, f64 rs, u16 maxTicks` |
| `5` | `CAUGHT` | `u16 species, u32 weightHundredths, u8 band, u64 valueCents, u64 bountyCents, u64 dexRewardCents, u8 flags` |
| `6` | `ESCAPED` | `u8 reason, u16 species, u8 band` (`reason`: `0` lost fight, `1` spat hook, `2` moved, `3` timeout, `4` replay too fast, `5` replay too slow) |
| `7` | `SPOOKED` | *(empty)* (hooked a nibble) |
| `8` | `MISSED` | *(empty)* (hooked after window) |

`band`: `0` normal, `1` trophy, `2` record-class. `CAUGHT` `flags`: `1` first of species, `2` frenzy, `4` release-only, `8` flagged inhuman input, `16` personal best.

### `WALLET` (`0xA2`)

```
u64 cents, u8 cooler, u8 coolerCap, u8 boatLevel, u8 vessel,
3 × u16 boxesBought, 3 × u8 sinceEpic, 3 × u8 sinceLegendary,
6 × f64 statTotals, u32 dexMask,
u8 hasPendingBox [, u8 tier, 3 × (u8 stat, u8 rarity, f64 boost)],
u8 kind, kind payload
```

`kind`: `0` update (no payload), `1` sold (`u16 fish, u64 cents`), `2` bought boat (`u8 level`), `3` opened box (`u8 tier, u64 priceCents`), `4` picked card (`u8 stat, f64 boost`).

### `FEED` types (`0xA4`)

`1` notable catch · `2` new server-best for species · `3` boat bought (`extra` = level) · `4` Legendary box card (`extra` = tier) · `5` zone Fishdex completed (`extra` = zone) · `6` frenzy started/moved (`extra` = zone; `playerId` = 0).

### `REJECT` reasons (`0x88`)

`1` bad state · `2` out of range · `3` not water · `4` zone locked · `5` cooler full · `6` not at a town · `7` not enough money · `8` already owned · `9` need previous boat · `10` sold out · `11` cooler empty · `12` rate limited · `13` bad input · `14` pick pending box first · `15` `USE` before cooldown (core) · `16` `LAYER` not allowed in this cell (core) · `17` `LAYER` locked for this player (core).
