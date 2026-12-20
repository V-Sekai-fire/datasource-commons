# Anime Atelier: the character atelier on the Commons (v1)

**Status:** Draft · **Contributors:** K. S. Ernest (iFire) Lee; V-Sekai

## 1. Overview

Anime Atelier is a browser-first character atelier: you shape, dress, and animate a 3D character in a
tab, then bring it into the one shared world. It is the Humanoit editor's workflow, remade by Gall's law
as a product on the V-Sekai Commons core.

Gall's law is the reason for the remake. A complex system that works is invariably found to have evolved
from a simple system that worked; a complex system designed from scratch never works. The inherited
Humanoit fork is a large editor built outward from the tool. Anime Atelier starts instead from the
simplest thing that works in the Commons — two people see each other in one world — and grows the editor
on top of that, slice by slice.

Everything here is FOSS, as all of V-Sekai's code is. The repository, `anime-atelier-commons`, is MIT and
public, forkable like the Commons fork it runs on. "Closed," in the Commons design, never means
closed-source: it names the *closed, complete set of primitives* the core fixes so the gate can referee a
change ([CORE.md](CORE.md)). Anime Atelier composes from that set and adds no new core primitive. That is
the only sense in which it stays inside the core, and it is no limit on who can fork it.

Anime Atelier is a product layer, like the build-and-share world the PRD describes ([PRD.md](PRD.md)). It
authors `avatar` content — VRM characters — and the one new verb it leans on is the player's own presence.
The reference headset is the Valve Steam Frame, and presence comes first ([PRD.md](PRD.md) §2.5).

## 2. What it uses from the Commons

Anime Atelier adds no subsystem. It draws on what the core already fixes:

- **The one shared world and the six verbs.** One persistent, single-shard world; `MOVE`, `USE`, `LAYER`,
  `SCULPT`, `COMMAND`, `TRAIN`, with no seventh ([CORE.md](CORE.md)).
- **The entity packet and its classes.** The 100-byte envelope carries a player as an `avatar` (class 1)
  with `tracked_part` (class 2) entities for head, hands, and hips; a non-player presence is a `persona`
  (class 3) ([PROTOCOL.md](PROTOCOL.md#classes)). Anime Atelier defines no new class.
- **The vis-check.** Who sees whom is halo 0: everyone within 50 m at full rate, nobody past 52 m
  (2 m hysteresis), under-layer peers by world-space distance ([CORE.md](CORE.md#what-every-player-sees),
  [PRD.md](PRD.md) §5).
- **The netphysd authority.** One process steps each island and relays presence on its existing tick
  (`fdbserver/netphys/`). The client draws; the authority decides.
- **The content face.** A character is an `avatar` artifact — a VRM, OCI/ORAS over casync chunks
  (SHA-512/256), fetched over HTTP/3 ([PROTOCOL.md](PROTOCOL.md#the-content-artifact-format)). Saving a
  character is publishing that artifact; there is no separate export.

The authority wire (the entity packet), the guest ABI, and the content face are fixed in the Commons
contract. Anime Atelier changes none of them. It adds one wire of its own, and only one: the local
contract between the browser and its Companion (§5).

## 3. The three seeds

The remake starts from three small things that already work, not from a blank repository.

### 3.1 The Nixie editor

The front end is a Three.js editor built on the Nixie widget set that already lives in the Humanoit tree
(`src/app/nixie/`: brand, color, navigation, panels, picker, project-bar). It is reused, not reinvented.
The pattern is NixieFX's (nixiefx.com): zero-install, no account, a Chromium File System Access API app
whose projects stay in a folder on the player's own computer, with LLM skills shipped for coding agents.
The editor renders the character and, later, the build UI; it never decides world state.

### 3.2 The nix shell

The reproducible nix devShell is the build and run gate. It is also the reason the project can travel: the
`/mnt/fire` drive detaches and resumes on another computer, so nothing the work needs may live only in
`/home`, `~/.cache`, or a per-user Companion home. The inherited Companion keeps its files in `~/Humanoit`;
Anime Atelier replaces that with on-drive state under the devShell. This is the real point of "nix shell" —
a desk another person can stand up from the drive alone.

### 3.3 The Companion

The Companion is the small native helper the browser talks to, carried from Humanoit's design
(`companion/server.mjs`): a local HTTP server with an exact-path allowlist and a pairing step, holding all
state on the drive. In the remake it also holds the client's **WebTransport presence leaf**. A browser
cannot present the mutual-TLS client leaf the edge's handshake needs, so the Companion stands in, exactly
as `fdbserver/netphys/netphys_wtclient.cpp` does, and speaks the same `fz_quic` WebTransport and
EntityPacket wire a native client would. The browser reaches the world through its Companion.

## 4. Minimum presence (the v0 bar)

The first working system is co-presence: two players, in one world, who see each other. Nothing else — no
face sculpt, no cloth, no build — is in v0. The bar is PRD §2.5 and the presence gate of PRD §6.

- **What it is.** Each player is an `avatar` with `tracked_part` head, hands, and hips, relayed in halo 0
  at full rate. A nameplate sends once, when the player comes into view. There is no commit per tick: the
  authority relays tracked parts on its existing tick, and only an avatar's resting place commits, through
  FoundationDB's own roles, at the silent-island rate. Movement is authority-decided — the client sends a
  direction, the authority clamps it to the world and to `V_MAX` ([PROTOCOL.md](PROTOCOL.md), `V_MAX` =
  500000 µm/tick).
- **How it is judged.** By frontier learning, not by a demo. A level is a situation family with eight
  seeds, success written before the run. The relay's levels: both peers inside 50 m; walking in across
  50 m; walking out past 52 m; oscillating in the hysteresis band; crossing a Morton tile edge; a peer on
  another layer; a crowd in one halo; and a teleport jump. Each level runs its planted defects — no
  hysteresis, per-layer distance, parts that never expire, a spoofed player id accepted, no speed limit —
  and counts only once every defect is found on 8 of 8 seeds.
- **The order of the levels.** The relay in simulation, then the relay on a real network with loss and
  reordering, then the Steam Frame client. A person in a headset is the last check, its own lane, never
  averaged into a rate. Bots carry the gate before any headset does, because a bot is a player under the
  vis-check: it sends tracked parts and reads its peers the same way.

## 5. The editor ↔ Companion protocol (the only new wire)

The Commons wire is fixed, so Anime Atelier adds exactly one protocol of its own: the local loopback
contract between the browser and the Companion. It is a small set of exact paths, served on loopback with
an exact-origin check and private-network CORS.

| Path group        | Purpose                                                               |
| ----------------- | --------------------------------------------------------------------- |
| pairing           | Approve a browser origin and open a session; the drive-local trust.   |
| status            | What the Companion offers right now (presence leaf up, tools present). |
| session           | Open and close a working session against on-drive state.              |
| content           | Import and export a VRM `avatar` artifact to and from the content face. |
| presence          | Start and stop the WebTransport presence leaf to a named authority.   |

The exact-path allowlist is a **security boundary**, as the inherited server puts it — "Exact paths only.
Never expose a new local middleware or file API by accident." It is not a closed-primitive-set design
contract; the "closed, complete set" framing belongs to the Commons core, where the gate depends on it,
not here. A fork may add a path. What the allowlist guarantees is that the Companion never grows a local
file or network surface by accident.

## 6. Burn-down (Gall's-law order)

Each slice names its gate and a planted control that must fail in the same run. A slice is done when it
passes the gate, not when it compiles.

- [ ] **Slice 0 — prove the island → client loop.** Run the WebTransport feed gate end to end
  (`fdbserver/netphys/run_feed_gate.sh`). It is written but has never run through: it stands up a
  single-node fork cluster, a seeded island, netphysd on the edge, and a client, and asserts the
  EntityPacket STATE feed reaches the client and a GRAB commits. Gate: the granted client sees its feed and
  commits; the control, an ungranted player, commits nothing and fails. Every presence slice stands on this.
- [ ] **Slice 1 — netphysd relays presence.** This is the datasource-commons change minimum presence
  needs, and it does not exist yet: `NetphysWire.h` carries only `CLASS_PROP` (4) and `CLASS_COMMAND`
  (128), not the `avatar`/`tracked_part` classes the contract defines. Add them and the halo-0 relay — no
  commit per tick, resting place at the silent-island rate. Gate: the vis-check differential matches the
  reference oracle (50 m enter, 52 m leave, under-layer peers included) and the workload is BUGGIFY-green
  (two same-seed runs print a bit-identical `Unseed`, fork-free, no `SevError`); a planted miss is caught.
- [ ] **Slice 2 — a presence bot sees its peer.** A headless two-session bot over the Companion's
  WebTransport leaf proves the §2.5 relay across the eight levels: 8 of 8 seeds per level, every planted
  defect found. The control is a level run with a defect left in — it must not pass.
- [ ] **Slice 3 — the browser draws it.** The Nixie and Three.js client draws two moving avatars and a
  once-only nameplate from the authority, through the Companion. Gate: the CUA play-through connects, sees
  the peer move, and reads the nameplate once. The control is the relay stopped — the client must show the
  lost-connection state, not a frozen ghost standing in the world.
- [ ] **Slice 4 and after (post-v0).** Load a player's VRM so each body is a real character, not a
  placeholder. Then grow the Humanoit editor — face, hair, cloth — as producers of `avatar` content that
  commit through SCULPT and save and share as OCI/casync artifacts. The editor features are use cases on
  the running presence slice, not the foundation under it.

## 7. The repository

`anime-atelier-commons` is a new public V-Sekai-fire repository, MIT, separate from the inherited
`anime-atelier` fork and its parked work. Its shape:

- A nix flake devShell: the build and run gate, and the on-drive home that replaces `~/Humanoit`.
- `companion/` — the local helper and the WebTransport presence leaf.
- `src/` — the Nixie widget seed and the Three.js client.
- `skills/` — the LLM skills for coding agents, in the NixieFX pattern.

Every component carried in clears a license audit before it enters the tree. The standing ruling is no
license-damages exposure across any component. Three.js, three-mesh-bvh, the Nixie widgets, and the VRM
loader are expected MIT-compatible; anything that does not clear is not carried. State lives on the drive,
never only in `/home`.

## 8. Honest scope and constraints

- The drive travels. Nothing the work needs lives only off `/mnt/fire`, and the Companion keeps no
  `~/Humanoit` home.
- Presence in netphysd is new work (Slice 1), not something the tree already does. The contract defines
  the `avatar` and `tracked_part` classes; the netphysd relay does not yet carry them.
- The island → client WebTransport loop is unproven until Slice 0 runs the feed gate through.
- The transport is WebTransport only. The WebSocket bridge (`layers/vsekaiCommons/game/web/ws_bridge.cpp`
  and the tidepool `app.js`) is ruled out as the base, so it is not the client this builds on.
- Commits follow the root and fork `AGENTS.md`: author and committer
  `K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>`, sentence-case imperative subjects, no
  prefixes, no AI attribution; pushed straight to `main`.
- This doc is a draft. Reconcile it against [design-doc-template.md](../../../design/design-doc-template.md)
  once the design settles, mapping these sections onto the template's Objective, Requirements, Detailed
  Design, and Testing sections.

## Changelog

- 2026-12-19: v1 (Draft). The Gall's-law remake of anime-atelier as `anime-atelier-commons`, a character
  atelier that is a product on the Commons core. The three seeds (the Nixie editor, the nix shell, the
  Companion); minimum presence as the v0 bar (PRD §2.5, §6); the one new editor ↔ Companion protocol; and
  a burn-down whose first working slice is co-presence, with Slice 1 (the netphysd `avatar`/`tracked_part`
  relay) named as new datasource-commons work.
