# MMO Server Challenge: PRD (v1)

## 1. What this is

A public challenge: **build any MMO you like, and make its server hold as many players as possible on one fixed machine** while staying correct and playable. The top 5 servers go to a community vote on which game is the most fun.

- **Phase 1:** we build our own entry, Tidepool, try to win our own challenge, and run the experiment: "how many players can it hold?"
- **Phase 2:** open it to community submissions.

**Design principle:** every entry speaks a small, fixed **core contract** ([docs/CORE.md](docs/CORE.md)): players moving around one shared 2D world, seeing each other, and doing one server-decided action (USE). Our bots play and referee that core, which is what makes scores comparable. **Everything else is free:** the theme, art, mechanics, economy, progression, client, and how the server works inside. Game features ride on extension opcodes (0xA0–0xFF) the bots ignore.

**Our reference entry is Tidepool**, a top-down fishing MMO: the fishing loop, real Gulf species, boats and loot-box upgrades, in one shared ocean. Section 2 describes it as an example of a full game on the core; nothing in it is a rule.

---

## 2. The reference game: Tidepool (our entry, not a rule)

Everything in this section is Tidepool's own design, sent as extension messages on top of the core. Other entries make their own games. Two things here come from the core: movement follows Tidepool's terrain map (land and piers are on foot, each boat has its own layer of water, and the 10 docks are where you launch or go ashore; the skiff is free, and buying a boat unlocks its layer), and Tidepool's Big Frenzy is the core hotspot, which lands in shore water where every new player's skiff can reach it. Its USE is a crab trap (press T).

### 2.1 The map

The map is 10,000 × 10,000 units, top-down. Land is on the west side; the ocean gets deeper as you go east.

```
x:  0 ──── ~1000 ──── +500 ─────────── 4500 ─────────────────── 10000
    │ LAND  │  SHORE   │   NEARSHORE    │        OFFSHORE         │
    │ towns │  water   │ reefs, rigs    │ shelf edge, blue water  │
    │ piers─┼──►       │                │                         │
```

- **Coastline:** a fixed wavy line, `coast_x(y) = 1000 + 120·sin(2πy/2500) + 60·sin(2πy/900)`. Everything west of it is land.
- **Zones** (by x, east of the coast):
  - **Shore water** is the first 500 units.
  - **Nearshore** runs from there to x = 4500.
  - **Offshore** is everything past x = 4500.
- **Towns:** 10 towns spaced every 1,000 units along the coast. Each has a **fish house** (sell your catch), a **dock** (where you board your boat), and a **shop** (boats and loot boxes).
- **Piers:** one every 500 units along the coast, 200 units long and 8 wide. You can walk out on them on foot.
- The terrain is a pure function shared by everyone, so the server, bot, and client always agree on where land and water are.

### 2.2 Getting around

| You are | Can be on | Speed |
|---|---|---|
| On foot (everyone starts here) | Land, piers and docks | layer 0 |
| **Skiff** (free) | Shore water | layer 1 |
| **Bay boat** (Pathfinder 2300 HPS, $100) | Shore + nearshore water | layer 2 |
| **Offshore boat** (Contender 44 ST, $1,250) | All water | layer 3 |

- **Movement:** the client sends a direction and the server moves you, so speed hacks are impossible. Everyone moves 100 u/s (5 units a tick), the core speed; boats differ in where they can go, not how fast. When the full step is blocked, the server slides along one axis or stops (core terrain rule).
- **Zones are walls:** the red buoys at the edge of shore water stop the skiff, the yellow buoys at x = 4,500 stop the bay boat. Each boat's layer is locked until you buy it (`REJECT(0x04, 17)` otherwise).
- **Boarding:** walk onto a dock and press E to launch your best boat. Drive back to any dock and press E to go ashore (which sells your catch).
- **Spawning:** new players spawn at a random point on the beach. This spreads players out instead of piling them into one town.

### 2.3 The fishing loop

```
CAST → WAIT (nibbles) → BITE → HOOK → FIGHT → CATCH → SELL → buy boats / loot boxes
```

1. **Cast** at a point within 80 units of you, into water. Your bobber is visible to everyone nearby. The bobber's zone decides which species table you roll from. Moving reels your line in.
2. **Wait:** the bite comes 3–15 s later, then adjusted:
   - faster with Bite Speed,
   - slower on a fished-out spot,
   - halved in a frenzy.

   0–2 fake **nibbles** come first, and hooking a nibble spooks the fish.
3. **Bite → hook:** you have a 0.5–1.5 s window to hook (shorter for harder species), plus 250 ms of network grace.
4. **Fight:** a hold-the-bar minigame with 5 fight styles and difficulty that scales with the fish.
   - The client simulates the fight at 60 fps from a server-given seed.
   - When it ends, the client sends only its **press/release tick list**.
   - The server replays the fight to confirm the result.
   - The sim uses only `+ − × ÷`, comparisons, and `floor` on 64-bit floats, so every language gets bit-identical results.
5. **Catch:** the server rolls species and weight (Normal / Trophy 1% / Record-class 0.05% bands). The fish goes in your cooler, whose size follows the best boat you own: 6, 15 or 30 fish.
6. **Sell** at any fish house. Docking a boat at a town sells automatically. Value is `round(weight_lb × dock_price × (1 + Market Price bonus))` in cents. Release-only fish pay a $1/lb conservation bounty on the spot. Completing a zone's Fishdex pays a one-time $50 / $400 / $2,500.
7. **Spend:**
   - **Boats** unlock new water.
   - **Loot boxes** (Tackle / Bay / Offshore tiers) show 3 upgrade cards for 3 different stats, and you **keep one**. Stats: Reel Speed, Line Strength, Rod Control, Market Price, Lure Luck, Bite Speed.
   - Box prices grow as `base × (1 + 0.12n)^1.5`. Soft and hard pity timers apply, the first box of each tier has at least a Rare, Tackle and Bay boxes sell out (20 and 30), and stats have diminishing returns.

**Fish stock:** the water is split into 100×100-unit cells. Each catch lowers its cell's stock, which grows back over time. Low stock means slower bites, which pushes players to spread out.

All numbers live in [`data/game_data.json`](data/game_data.json): species, weights, prices, rarity, fight styles, boats, boxes, odds, pity, and stat caps. Exact formulas: [`crates/common/src/rules.rs`](crates/common/src/rules.rs). Exact wire format: [`docs/PROTOCOL.md`](docs/PROTOCOL.md).

### 2.4 The Big Frenzy (the swarm event)

This replaces the World Boss and keeps the same purpose: a moving crowd that breaks static sharding.

- One **Big Frenzy** is active at a time, in **shore water** so every player can reach it, even on foot.
- It **moves every 60 s**, exactly 3,000 units from the last spot, to somewhere in shore water or on a dock (the core hotspot path, redrawn until it lands where the map's `hotspot 2` header allows), with a 200-unit radius. Shore water is 500 units wide, so the edge nearest the beach is in casting range from the sand.
- Positions come from `HOTSPOT_SEED` (revealed at run start; it is the core hotspot) through a specified PRNG (splitmix64), so the bot can verify them and nobody can pre-tune.
- **Inside it, rare fish are much more likely and bites come twice as fast.** Crowds sprint down the beach every minute. That gives us the video's dot-map shot.
- Smaller per-zone frenzies also pop up nearshore and offshore.

### 2.5 Multiplayer and UI

- **See everyone nearby:** their position, whether they're on foot or in a boat, and their bobber and fishing state (casting, waiting, fighting).
- **Nameplates:** names are sent once, when a player comes into view.
- **Local chat:** speech bubbles shown to players within view. Max 1 message per 2 s per player.
- **Live feed (global):** Trophy and Record-class catches, Epic/Legendary species, boat purchases, Legendary box pulls, and frenzy alerts. Every online player gets every feed event.
- **Minimap:**
  - The client draws the static terrain itself.
  - The server sends frenzy positions plus a **32×32 player-density heatmap every 5 s**, so you can see where the crowds are.
- **Fishdex and records:** your personal collection, sent only to you.

---

## 3. The machine

| | |
|---|---|
| Server | **AWS `c6in.2xlarge`**: 8 vCPU (Intel Ice Lake), 16 GiB RAM, Ubuntu 24.04 LTS, in us-east-2. Every official run uses this type. Anyone can rent the same box by the hour (about $0.45/hr on-demand) to test before submitting. |
| Load generator | AWS `c6in.8xlarge` (32 vCPU, 50 Gbps baseline), running one bot process. Bigger than the server so the bot never limits the score. |
| Network | Both boxes in one cluster placement group in one availability zone, talking over private IPs. The server's NIC is an 8-queue ENA with a **12.5 Gbps sustained baseline** (40 Gbps burst). Ordinary instances such as `c6i`/`c7i` only *burst* to 12.5 Gbps and sustain about 3 Gbps, which is why we use the network-optimized "n" type; see the bandwidth estimate in §7. The security group allows all traffic between the two boxes. Each run records the ENA `*_allowance_exceeded` counters (`ethtool -S`), so a step that fails because of cloud limits rather than the server can be spotted. |
| File descriptors | `ulimit -n` = **1,000,000** on the server *and* the load generators, set through `limits.conf`, systemd `LimitNOFILE`, and `fs.nr_open` / `fs.file-max`. We provide the setup script. |
| Network tuning | Our script also raises `somaxconn`, SYN/netdev backlogs, socket-buffer and UDP memory limits, and conntrack limits, and turns on packet steering (RPS) only when the NIC has fewer queues than cores. Entrants may add their own `sysctl` settings (listed in the submission). |
| Networking stack | **Normal kernel sockets only.** Any socket API is fine (epoll, io_uring, `sendmmsg`/`recvmmsg`, UDP GSO/GRO, `SO_REUSEPORT`, busy polling). **Kernel bypass is not allowed:** no AF_XDP, DPDK, netmap, raw/packet sockets for game traffic, eBPF/XDP programs that handle or build game packets, custom kernels or kernel modules. The contest is about the server, not about skipping the network stack. |
| Ports | The server listens on **UDP 7000–7015** (each client talks to one port), so one load-gen IP can hold far more than 64k players. |
| Persistence | Pure in-memory. No database. |
| Languages | Anything. Multiple processes on the box are fine. No GPU and no other machines. |

---

## 4. Protocol (the core is fixed)

The full contract is [docs/CORE.md](docs/CORE.md); byte layouts of the transport are in [docs/PROTOCOL.md](docs/PROTOCOL.md#udp-transport). In short:

- **Transport: UDP**, fixed wire format: a cookie handshake, two lanes (positions unreliable, everything else numbered, acked and resent), datagrams of at most 1,400 bytes. How you pack, batch, pace and resend is up to you (GSO, `sendmmsg`, io_uring, any number of sockets and threads), short of kernel bypass.
- **Client → server (core):** HELLO, MOVE (a direction, never a position), USE.
- **Server → client (core):** WELCOME, STATE (13-byte records: id, x, y, flags), LEAVE, INFO (name), RESULT (USE outcome and balance), HOTSPOT, TICK_END (every player, every tick), REJECT.
- **Opcodes 0xA0–0xFF in both directions are yours** for everything your game adds. The bots ignore them, but whatever your game sends a human it also sends a bot.
- Movement is exact: 100 units/s in the last MOVE's direction, clamped to the 10,000 × 10,000 world and to the game's terrain map (players slide along walls and stop in corners; a LAYER message switches layer where the map allows it). No map means an open world.
- USE rolls one outcome from the published table in `data/core.json`; the bots check the odds and every balance.
- The reference server, bot and bridge also speak the same core over TCP (`--transport tcp`) for local development and comparison.

---

## 5. Visibility and tick rules

- **Tick rate:** 20 Hz (one tick every 50 ms).
- **Area of interest:** every player gets every other player within **150 units**, and nobody beyond **155** (5-unit buffer against flicker).
- **Update rate by distance:**

| Distance | Minimum update rate | Entering and leaving view |
|---|---|---|
| 0–50 units | every tick (20 Hz) | immediately |
| 50–155 units | at least every 4th tick (5 Hz) | within 4 ticks |

- **The far ring runs at 5 Hz, entering and leaving included.** A player who comes within 150 units must be in view (INFO, then records) within 4 ticks, and immediately if they come within 50. A player who goes past 155 must get a LEAVE within 4 ticks. A position record for a player farther than 155 is never allowed. (v0.3 required far-ring enters and leaves on the exact tick, which forced every server to re-check every neighbor 20 times a second just to catch crossings, while their positions only need updating 5 times a second.)
- Sending more often is always allowed. Distance throttling, encode-once fan-out, incremental visibility and compact packets are where entries compete.

---

## 6. The load test

### Bot behavior

Bots play the core only; they don't know or care what your game is. **Nothing is pre-granted:** every bot starts with a zero balance wherever you spawn it.

- **40% Wanderers** walk between random points up to 1,500 units apart, pausing now and then.
- **40% Swarmers** crowd the hotspot (a seeded point that jumps every 60 s, anywhere on the map) and all run when it moves. This is what builds the dense crowds.
- **20% Users** mostly stand still and USE every couple of seconds; everyone else USEs every 10–20 s.
- **1% churn per minute:** bots disconnect and reconnect as new players.
- **Deliberately invalid actions:** now and then a bot USEs again right after a RESULT, before the 1 s cooldown, and checks that the server rejects it.

### What the bot checks

Bots in the same load-gen process share a clock and know each other's true positions and inputs, so they can cross-check the server. Everything the server sends is untrusted: a malformed or impossible core message is a **protocol violation** and fails the step.

| Check | Pass condition (per step window) |
|---|---|
| Tick jitter* | P95 < 50 ms, P99 < 100 ms |
| **Input latency** | On the bot's own clock, from sending an input to seeing its effect (MOVE → acknowledged in TICK_END, USE → RESULT): P95 < 100 ms, P99 < 150 ms. Catches servers that delay everything by a constant amount. |
| Coverage | Every connected bot keeps getting a `TICK_END` every tick. A connection silent for 1 s counts as 20 missed ticks, then a drop. **Missed ticks + dropped connections < 0.5% combined.** ≥ 99% of the target player count connected. |
| Late data | A STATE record only counts if it arrives before its tick's `TICK_END` |
| Visibility | ≥ 99.9% of checks pass: a bot within 49 units for 5 ticks appears in this tick's STATE; one within 148 for 5 ticks appears at least once in the last 4 ticks |
| No over-sharing | No record describes a player more than 155.5 units away (≤ 0.01% violations) |
| Positions | What others see for a bot matches that bot's own `TICK_END` position for the same tick |
| Movement | Every step is exactly 5 units in the acknowledged direction (clamped to the world); a step where the direction just changed never exceeds 5. MOVE acknowledged within 10 ticks. |
| **USE** | Answered within 2 ticks; every balance exactly the sum of the rewards; a USE inside the 1 s cooldown rejected; ≥ 1 answered USE per player-minute |
| Hotspot | Announced on join and within 2 s of every move, at the seeded position |
| Transport | Valid frames; no datagram over 1,400 bytes |
| Login | ≥ 99.9% of HELLOs get a WELCOME within 2 s |
| **Odds (whole run)** | USE outcomes within 5σ of `data/core.json`. **A failed odds test invalidates the whole run (score 0).** The 5-minute confirm run needs at least 1,000 USEs for a conclusive test. |

Rule checks tolerate at most 0.2% failures, and only to absorb bot-side timing races. The thresholds live in `crates/bot/src/main.rs` (`Limits`).

\* *Tick jitter:* tick *N* is "due" at `start + N × 50 ms`. Each connection learns `start` from its earliest ticks (over a rolling 30 s window, so clock drift between machines doesn't accumulate), then measures how late each `TICK_END` arrives. No clock sync needed. This measures jitter only; input latency covers constant delay.

**Load generator health.** The bot measures its own event-loop lag. If more than 1% of its loop iterations take over 10 ms, the step is **void** (not failed): the run stops and needs more load-generator capacity. If a bot thread stalls or crashes, the run is void.

**Not verified:** INFO before the first STATE, LEAVE timing, and anything in your extension messages. Everything in your game beyond the core is judged by players in the fun round, not by bots.

### Scoring run

1. **Ramp:** start at 1,000 players and add 1,000 every 60 s.
2. A step **passes** if every check holds during its last 45 s.
3. **Half step at the top:** after the first failing step, the bot drops 500 players and judges that count too. So a server that passes 18,000 and fails 19,000 still gets a chance at 18,500.
4. **Score = highest passing step** (including the half step).
5. **Confirm:** a fresh run ramps up to that player count at the same pace (steps not judged), then holds it for **5 minutes** with every check passing. If it fails, step down 1,000 players and hold again, until a hold passes. **The score is the highest count that passes the hold.** (On our server the hold is about 2,000 players stricter than the ramp: in a ramp the newest players are still walking in from where they spawned, while in a hold everyone has settled into the hotspot crowd.)
   - Why ramp in: connecting everyone at once puts the whole population on the beach together. On the reference box that crowd sent ~70 KB/player/s, against ~46 KB at the same count in the ramp, and even a server that passed the ramp at 18,000 failed an all-at-once hold at 17,000.
   - **Crowd density follows the clock, not chance.** The Big Frenzy path is fixed by the seed, so each minute of a run puts the crowd in the same place every time. Some minutes are much tighter than others (on our runs, minute 9 peaked at ~75 KB/player/s). Every entry faces the same bumps, and repeat runs of the same build gave the same score.
6. **Tie-break:** lower tick-jitter p99 at the scoring step during the 5-minute hold, then lower average bytes per player per second. (Bytes alone barely separate entries: the protocol fixes most of them, and every build we made landed at 44–47 KB.)

The first 15 s of each step are unmeasured by design (new players are still joining).

Official runs use **one bot process**. Cross-checks currently pair bots handled by the same load-generator thread. We do not claim that grouping is unobservable. Inferring it by any means (source port, arrival timing, connection order) and treating pairs differently is special-casing bot traffic and disqualifies the entry; top entries' source is audited for this. A later version will cross-check across threads.

---

## 7. Our entry: how we try to win (Phase 1)

We build it as if we were competing.

**Language: Rust.** No GC pauses, full control over memory layout and syscalls.

**Architecture:**

- **UDP IO threads (one per port, 16 ports 7000–7015):**
  - Each IO thread owns one non-blocking UDP socket's receive side: cookie handshakes, acks, reliable reordering, incoming client frames, and 5-second idle timeouts.
  - Incoming frames are parsed into compact input structs and pushed onto queues drained by the game tick.
- **One simulation step per tick (20 Hz / 50 ms budget):**
  - Drain incoming network events and apply player actions.
  - Move players exactly 5 units per tick along their last direction, advance fishing timers, update the Big Frenzy hotspot, and regrow fish stock.
  - Replay finished fishing fights (deterministic 60 Hz float steps, taking only microseconds per fight).
  - Hot per-player fields live in flat struct-of-arrays layout so fan-out stays cache-friendly.
- **Spatial grid, rebuilt every tick:**
  - 25-unit cells (`400 × 400`), built with a counting sort into flat arrays. No hash maps, no per-tick allocations.
  - Each row of cells is scanned only across the width of the 155-unit AOI circle at that row's nearest edge.
- **Encode once, fan out in parallel (`rayon` across 8 cores):**
  - Every player's 13-byte core `STATE` record is encoded once per tick.
  - Each worker builds updates for its slice of viewers, applying distance-tiered rates: within 50 units every tick (20 Hz), and 50–155 units at 5 Hz **staggered by player id** (`(tick + id) % 4 == 0`) so load stays even across ticks.
  - Enter/leave diffs come from a sorted visible-id list per client (a merge diff, no hashing).
- **Two-lane UDP sending (`sendmmsg` batching):**
  - Reliable messages (joins, chat, results, enters/leaves, extensions) are packed first and resent after 5 ticks if unacked; unreliable `STATE` and `TICK_END` frames follow in datagrams of at most 1,400 bytes, flushed in batches via `sendmmsg`.
  - Slow clients whose reliable backlog exceeds 512 KB get dropped instead of stalling everyone.
- **Global fan-out:** feed and minimap events are serialized once into shared buffers and queued across all connected clients.

**Bandwidth & measured official result:**

- A swarmer sees ~400 players. About 44 of them are inside 50 units, for **~130 records per tick** (~2 KB/tick, or ~40–50 KB/s per swarm player). 3,000 swarmers already send roughly 1 Gbps.
- **Measured on the official `c6in.2xlarge` (November 30, before terrain maps; re-measured at the official runs):** Tidepool passed the ramp up to **15,000 players** and confirmed **13,000 players** on the full 5-minute hold (p95 tick jitter 31 ms, p99 35 ms, 100% of 62.9 million visibility checks, ~680 MB/s / ~5.4 Gbps outbound, zero UDP drops and zero ENA allowance drops). At 14,000–15,000 players on the 5-minute hold, fan-out hit 49 ms out of 50 ms (~780–817 MB/s). On an earlier 2.5 Gbps single-queue VM, the same server topped out at 5,000 players from packet loss, which is why the official box uses a 12.5 Gbps `c6in` NIC.

**Also in Phase 1:**

- The load-test bot (Rust), including the shared fight sim and all the checks.
- The setup script (fd limits, sysctl).
- A browser client (Canvas 2D, top-down, minimap).
- A WebSocket ↔ UDP bridge so people can play in a browser (browsers can't send raw UDP).
- A dot-map recorder for the video.

---

## 8. Leaderboard and the fun round

The two tests are completely separate. The load test is bots only (no humans during the ramp or the 5-minute hold). The fun round happens afterwards, only for entries that passed.

1. **Performance leaderboard:** every valid entry, ranked by score.
2. **Top 5 go to the fun round.** Each runs publicly for a set window with ~1,000 bots in the background so the ocean feels alive, and the community plays.
3. **Community vote** ranks the top 5 on fun. **Best MMO** goes to the vote winner and **Most Players** to the #1 score.
4. **How people play:** we ship the official browser client and the WebSocket ↔ UDP bridge. The bridge runs on a separate machine, not the server box. Entrants can fork the client to show their extension opcodes.

## 9. Fair-play rules

- **Same build and config** for the load test and the fun round. No "benchmark mode".
- **No special-casing bot traffic.** Bots are players: whatever your game sends a human (extension messages included), it sends a bot too, from the same code path. A server that sends rich game data to humans and bare positions to bots is out.
- **Browser client required.** Ship a playable browser client in `web/index.html` (committed directly or built into `web/` by `build.sh`). We host the top 5 live in the browser via our WebSocket bridge (`crates/bridge`), which passes the core plus any `0xA0–0xFF` extension opcodes through.
- **One entry per person, open source (MIT).** Official runs are done by us directly from your submission folder in the Pull Request.
- **Submission:** a Pull Request adding `submissions/<game-name>-<github-username>/` before December 26, 2026, with `install.sh`, `build.sh`, `run.sh`, optional `setup.sh` (sysctl settings, runs as root after `ops/tune-linux.sh`), `web/index.html`, `README.md`, and server source. `run.sh` runs non-root with `HOTSPOT_SEED` and `PORT` (default `7000`) and must accept UDP players on ports `PORT..PORT+15` within 30 s.
- **One box only:** no other machines or services.
- **Normal kernel networking only:** no kernel bypass (see §3).
- **Rule freeze & disqualification:** v1 rules are frozen for this challenge. Breaking any rule disqualifies the entry.

## 10. Design notes

- **Spawn points are each game's choice.** Spreading spawns out thins crowds and raises the score; that's a legitimate design lever, and the fun round judges whether the game still makes sense.
- **Terrain through one shared map.** Games can have walls, water and layers, but only as a terrain map the bots also load, so every step stays checkable across completely different games. Validity rules (at most 20% blocked, one connected map, open ground under every hotspot) stop terrain being used to thin crowds.
- **Lighter games vs. richer games.** The performance benchmark measures capacity, and the top-5 community fun round ensures winners are real games people enjoy playing.
- **Cross-thread verification.** Cross-checks currently pair bots handled by the same load-generator thread. Inferring that grouping and treating pairs differently violates the no-special-casing rule and disqualifies the entry (verified by auditing top entries' source code).
