# RFD66606-5013 — entity-server in ETNF (M2 first slice)

Starts the **M2** engine (relational query + ETNF + the authoritative zone sim) by modelling the
**entity-server** — the sibling of the feed-server in `V-Sekai-fire/transport-feed-entity-servers`: a
64 Hz UDP tick over a fixed 100-byte, **all-integral** entity packet (`datasources/entity-packet`,
RFD 2442/2443), routed by `V-Sekai-fire/transport-zone-relay`. The transport tier already exists; this
spike models its **authoritative state** in the store so the zone sim can be a Flow stored proc (5010/5011).

## Question
Does the entity-server's authoritative state model in **ETNF** (no NULLs, satellite relations) with:
1. the **64 Hz tick decoupled from durable commits** (commits are the gated subset — see 5012, ~4–10/s
   per player, not 64/s), so the relay carries movement and the store carries only authoritative mutations;
2. the **area-of-interest (AOI) read** expressed as one relational-logic **range query** over a
   positional key (no hot keys — the only lever, since multi-datacenter is a non-goal); and
3. the mutation committed over the **5011 Flow-actor storage path** — the raw get/set/commit ECALLs are the storage *substrate*; the guest-facing surface is the engine's referee-gated guarded commit (see `docs/design/stored-procs-under-flow-engine.md`)?

## The packet (contract, 100 B, integral — models exactly, no floats)
Canonical fields (source of truth `V-Sekai-fire/contract-entity-packet`): `gid` · `pos` (pumx/pumy/pumz,
Int64 µm) · `vel` (velx/vely/velz, Int16) · **`accel` (accx/accy/accz)** · `hlc` · `class_owner` ·
`sub_index` · `rot` (swing_x/swing_z/twist, Int16) · `payload` (+ reserved). **NOTE:** the copy vendored in
`transport-feed-entity-servers/datasources/entity-packet` is **stale** — missing `accel`, inconsistent
golden CSV; that subtree needs updating. This model follows the upstream contract.

## The store is a logic database; ETNF normalization sits on top
The store is a relational-**logic** database (goal-directed Datalog/miniKanren — "a relational DB is a
logic engine", RFD). **Normalization (ETNF) is layered on the logic engine, not a query bolted onto a
table store:** the relations below are **logic predicates**, normalized to ETNF — one fact per relation,
no NULLs (a missing optional is an absent tuple, e.g. the `SubIndex`/`Payload` satellites). The AOI read
is a goal-directed **logic query** over these predicates; the tick-commit **asserts** the authoritative
facts (`Transform`, `Clock`) guarded by the `Owner` predicate. M2 = normalization on the logic engine.

## ETNF model (one relation per fact, keyed by `(zone, gid)`; no NULLs)
- **Entity**`(zone, gid) → class` — existence + kind. (zone = world instance.)
- **Transform**`(zone, gid) → pumx, pumy, pumz, swing_x, swing_z, twist` — authoritative pose (µm / i16).
- **Motion**`(zone, gid) → velx, vely, velz, accx, accy, accz` — velocity + **acceleration** for the
  relay's dead-reckoning (RFD 2443 Makima kernel).
- **Owner**`(zone, gid) → owner` — the REBAC/authority tuple (RFD 2200): only the owner may commit the entity.
- **Clock**`(zone, gid) → hlc` — the version stamp the strict-serializable commit advances.
- **SubIndex**`(zone, gid) → sub_index` — present only when the entity has sub-components (**satellite**: a
  row exists iff non-zero → no NULLs).
- **Payload**`(zone, gid) → bytes` — the 36 B opaque blob (**satellite**: present iff non-empty).

Positional encoding: the spatial key is an order-preserving interleave of `(zone, pos)` so an AOI box is
a **contiguous range read**, and a zone's entities **spread across FDB key-ranges** (no hot storage team).

## The two M2 operations to build
- **Authoritative tick-commit** (single-row): owner-checked (`Owner`), bump `hlc`, write `Transform`
  (+ `Motion`) for one `(zone, gid)`. One durable commit = one row, no batching (non-goal). This is the
  5012 workload, now with a real schema + REBAC check in the commit.
- **AOI query** (relational-logic / goal-directed): "all `(gid, Transform, class)` in `zone` whose `pos`
  is within box B" — a range read over the positional key + a join to `Entity`/`Owner`. This is the 9
  interest-reads-per-commit from 5012, now a real query the logic engine answers.

## Plan / next
1. Lean ETNF schema (`spec/`) for the relations above + the positional key codec (reuse 5001 FdbStorage).
2. A Flow actor (extend 5011 `FlowRVStore`) that runs: AOI range read → owner check → tick-commit, over FDB.
3. Replay a `packet_golden.csv` trace: decode packets → commits + AOI reads → prove interp≡JIT determinism
   and that the stored authoritative state round-trips the packet contract.
4. Feed it the 5012 committer-shaped load (zone-local, hotspot, REBAC) to measure commits/s with a real schema.

## Implemented — step 1 (this PR)
All under `spec/Hidama/`, so the CI `spec` build gates it:
- `EntityPacket.lean` — the 100-byte integral decoder/encoder, reimplemented from the upstream
  contract at Lean v4.34.1 (offsets, scales, class/owner + command sub-index split).
- `EntityEtnf.lean` — the seven relations keyed `(zone, gid)` on the `Store` model, satellites
  present-iff-non-zero (no NULLs); `assert`/`read` round-trip proved by `#guard`.
- `PositionalKey.lean` — Morton (Z-order) key on the tuple codec (encoder + per-axis cell
  containment ported from `contract-spatial-oracle`, MIT); proves a prefix cell is one contiguous
  code interval (`code_in_prefix`) and that a shared zone drops out of key order
  (`lexLt_append_left`), so an AOI box is read as octree prefix-cell ranges (`aoiCell`) + an in-box
  filter — not one range (a Morton box never is).
- `GoldenReplay.lean` + the `etnf-golden` exe / CI step — replays the vendored 64-row
  `packet_golden_full.csv`: every row decodes → re-encodes → round-trips the ETNF store, and all 800
  single-bit flips of row 0 are caught (`evidence/etnf-golden.txt`).

Steps 2–4 (the Flow commit actor, the actor-driven trace, and the live 5012-shaped load) are the
remaining slices.

Relates to [[5011]] (Flow storage), [[5012]] (commit budget + load shape), the entity-packet contract,
`transport-zone-relay`, and `docs/design/commit-scaling.md`. M2 engine does not exist yet; this is its
first modelled slice.
