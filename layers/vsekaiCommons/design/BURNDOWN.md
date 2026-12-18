# Burn-down: the V-Sekai Commons FoundationDB layer

**Status:** Living · **As of:** 2026-12-17 · **Contributors:** K. S. Ernest (iFire) Lee; V-Sekai

What the morph still owes. The contract is [CORE.md](CORE.md),
the product is [PRD.md](PRD.md), the wire is [PROTOCOL.md](PROTOCOL.md).

## The rule

Every directory under `layers/` is a FoundationDB layer: it puts its state in the database. A directory
whose files never touch the client is a library that happens to sit in `layers/`, and the word stops
meaning one thing. `.github/scripts/check_layers_are_fdb.py` enforces it, with a planted control that shows
the gate can fail.

## The morph

- [x] **Every directory under `layers/` is a layer.** Eight of fifteen were not: the game's own code
  (`wire`, `json`, `tidecore`, `tidepool`, `tickpool`, `udp`), the Morton key space, and the design
  contract. The gate names them and the tree passes.
- [x] **The game's code lives inside the layer that uses it.** `wire`, `json`, `tidecore`, `tidepool`,
  `tickpool` and `udp` are now `game/` subdirectories, not siblings of the layer.
- [x] **One Commons layer.** `layers/vsekaiCommons` holds `design/` (the contract), `fdb/` (the rows in
  FoundationDB), `morton/` (the key space) and `game/` (the game on them). The name it carried before —
  tidepool, the challenge's reference game — is gone from the tree.
- [x] **The client path is named.** PRD §7 now says the web client is the client and the native client is
  paused.
- [ ] **The web client talks to the Commons layer.** Three steps, in order; the first is written and
  building, the other two are not started.
  - [x] **A bridge from the browser to the authority.** `game/web/ws_bridge.cpp` terminates WebSocket on
    one TCP port through Flow's own listener and connections and forwards the frame stream to the
    authority's first port untouched. The client's `connect()` already opens `/ws`, so the client needed no
    change to have somewhere to go.
  - [ ] **Something serves `game/web/`.** Nothing does: `index.html`, `app.js` and their modules are files
    on a disk, and the bridge answers a WebSocket on a port. The browser needs an HTTP origin for the page
    and a `/ws` on the same origin, or a page served from one origin cannot open a socket to the other.
  - [ ] **The two meet, and a gate says so.** Start the authority, the bridge and the page; connect; send
    the client's HELLO; assert a WELCOME whose id came from a row the authority wrote to FoundationDB. The
    control is the bridge stopped: the client must show the lost-connection dialog, not an empty world.
- [ ] **The second port: client-facing HTTP/3 (QUIC)/WebTransport.** The browser has no transport until it
  lands: a server connection demultiplexer, reliable and unreliable datagram lanes, and the browser client
  on it. The fz QUIC crypto is aligned to OpenSSL and gated.
- [ ] **The recovery freeze is masked.** The client dead-reckons from the packet's `vel`/`accel` across the
  ~3–4 s transaction-system recovery, so a player sees motion rather than a freeze. Blocked on client
  prediction in `game/web/app.js`; the control is prediction off, freeze visible.
- [ ] **Sub-island handoff (RZ.3).** A player's authority migrates across copies as its key crosses a range
  boundary while its session stays pinned. The sim-row codec has landed; the atomic Morton key-move under
  the owner lease and the input queue have not.
- [ ] **Unlock write-throughput scaling by cores.** The ~1,000 commits/s wall is a minimal transaction
  system. The core-pinned harness has landed; standing it up and measuring the player ramp under the marks
  has not.
- [ ] **One `core.json`, not two.** `game/data/core.json` and `design/core.json` are different documents
  with the same name: the first is the challenge's contract (a 10,000-unit world at 20 Hz), the second is
  the Commons core (64 Hz, concentric halos, the party). Both are read by code that believes it is reading
  the contract. One of them is the contract; the other is a game's numbers, and it should say so.
- [ ] **RelEngine as a migration layer.** A persisted-schema change ships a migration in the
  relational-logic language. First exercise: a `VERSION` byte on the `ent`/fabric row, which has none.
