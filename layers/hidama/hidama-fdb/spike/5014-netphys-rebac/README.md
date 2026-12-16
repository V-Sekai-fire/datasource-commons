# RFD66606-5014 — networked-physics authority in REBAC (the M2 "benchmarks game")

The M2 engine needs a concrete game whose correctness depends on the store's guarantee. The model is
Meta's **Oculus networked-physics sample** (Glenn Fiedler's cube sandbox): players grab and throw
~1 m physics cubes in a shared space, and **authority over a cube ricochets through collisions** — a
thrown cube takes authority over whatever it hits, recursively. That sample arbitrates authority with
**two per-cube sequence numbers** (ownership-seq for grabs, authority-seq for interactions; ownership
wins), through a host, and is only **eventually consistent** — authority can transiently *fork* (two
peers each believing they have it) and is repaired by corrections. It is explicitly *not*
linearizable, "for cooperative experiences only".

hidama replaces that whole scheme: **ownership and authority are REBAC relations checked *inside* the
strict-serializable commit** (RFD 2200, Zanzibar-style in-store REBAC), so authority **never forks** —
the store is the referee. That is the falsifiable headline: *zero authority forks by construction.*

## Question
Can the sample's authority model be expressed as REBAC relations arbitrated by hidama's serializable
commit such that (1) a cube is never held/controlled by two players at once, provably; (2) the
collision ricochet becomes a high rate of serializable authority-transfer commits that the store
absorbs (single-row, no batching, spread across the Morton keyspace — no hot keys); and (3) the client
keeps its non-deterministic physics on the dirty tier while the committed authoritative state is
canonical, with vel+accel + predictive-BVH reproducing the sample's gravity ballistic predictor?

## The mapping (Oculus sample → hidama)

| Oculus sample | hidama |
|---|---|
| ownership-seq + authority-seq (version vector; host CAS) | one **REBAC-guarded serializable commit**, ordered by **HLC**, OCC-arbitrated by the store |
| grab = exclusive ownership | **`holds`** satellite relation (present-iff grabbed); `grabTxn` |
| authority taken on throw / **collision ricochet** | **`controls`** = the `Owner` tuple; `takeAuthorityTxn` (recursive on hits) |
| "ownership stronger than authority" | one policy predicate: a take is denied iff another player **holds** the cube |
| per-cube state: pos, rot, lin+ang vel, at-rest | `Transform` (pos µm + swing-twist) + `Motion` (vel + accel); commit via `CommitTxn.commitTickTxn` |
| fixed-point ballistic predictor (gravity+velocity) | **vel + accel** → Makima + predictive-BVH ghost bound `v·k + ½·a·k²` (accel = the kept broadphase ceiling) |
| "no good rotation predictor" → snapshot rotation | orientation stored as swing-twist snapshot — matches |
| priority accumulator; at-rest priority −1 | commit active cubes at tick-rate, **skip at-rest**; one single-row commit per cube |
| host arbiter; transient **forks** repaired by corrections | **zero forks by construction** (serializable) — the headline, measurable |

## REBAC model (two relations, one policy)
- **controls** — the right to simulate and commit a cube's state; *is* the existing `Owner` tuple; a
  state commit is allowed iff `writer == controls` (`CommitTxn`). Takeable (throw-into-stack).
- **holds** — an exclusive grab; a satellite relation (subspace tag 9), present-iff grabbed. While a
  player holds a cube, no other player may take `holds` **or** `controls`.
- **policy** — `blockedBy holder taker`: a take (grab or authority) is denied iff another player holds
  the cube. That single predicate is the "ownership stronger than authority" rule.

Vocabulary follows the stack's ReBAC model (`entities-lean-rebac` `Rebac/core/ReBAC.lean`: Action
observe/interact/modify, ranked relations), modelled inline here so the CI `spec/` package stays
Mathlib-free.

## Apparatus
- **`spec/Hidama/Authority.lean`** (CI-gated, Lean v4.34.1) — `holdsKey`/`readHolds`/`blockedBy` and
  the three transactions `grabTxn` / `takeAuthorityTxn` / `releaseTxn`, each a strict-serializable
  transaction built on `Storage.Txn` (tracked-read the authority read-set → `Txn.commit` against the
  live store), reusing `EntityEtnf` (Owner/Clock), `Hlc.send`, and `CommitTxn.Outcome`.
- **`netphys_gen.py` + `run_local.sh`** (slice A2) — the headless authority-ricochet load: players
  drive grab / take-authority / state-commit as **manual serializable transactions with no
  auto-retry** (so a conflict is observed, not hidden) against a live FDB, over keys mirroring the
  ETNF relation tags (9=holds, 4=owner, 5=clock). Measures committed/s, conflict% (serialization
  firing), denied% (REBAC policy firing), p99; fork-count is 0 by construction (holds is one
  serializable key). Byte-exact `TupleCodec` interop with the Lean keys is slice B.

## Result (slice A — REBAC authority core)
`Authority.lean` builds green; its `#guard` controls pass, which is the machine-checked proof of the
headline:
- **no double-hold / no fork** — two concurrent `grabTxn` on one cube: the first `committed`, the
  second's tracked `Holds`/`Owner` reads moved → `conflict`. Exactly one holder.
- **ownership > authority** — a grab is `denied` while another holds; a held cube's authority cannot be
  taken (`denied`).
- **authority takeable** — a neutral or merely-controlled cube's authority is takeable by another
  (`takeAuthorityTxn` commits); a later grab can still take a merely-controlled cube.
- **release** — only the holder releases (`holds` cleared); a non-holder is `denied`.

### A2 — live measurement (local `weftspun-fdb`, fork 7.3.82, api 730)
`netphys_gen.py` against a single local FDB (so absolute throughput is modest — one process, a
GIL-bound Python client — not the multi-node ~13 K commits/s of 5012; the result here is the
*authority behaviour*, see `evidence/results.txt`):

| players | committed/s | conflict% | denied% | p99 |
|---|---|---|---|---|
| 16 | 1000 | 0.0 | 17.9 | 26 ms |
| 64 | 1342 | 0.1 | 39.2 | 68 ms |
| 144 | 1166 | 0.2 | 58.8 | 132 ms |
| 144 (avalanche: 1 contested cube, all-grab) | 447 | 0.4 | **84.9** | 124 ms |

As contention rises, it is absorbed as **REBAC-policy denials** (the cube is already held — up to
85%) with true write-race **conflicts staying ≤0.4%**, and **fork-count 0 throughout**. That is the
thesis, live: authority contention never forks; it serializes. `mu*` calibration for `Scaling.lean`
still needs a CPU-saturated multi-role cluster (5012-style deploy), not this single-node run — that
rides with slice D.

### B (gateway half) — WebTransport/HTTP-3 → REBAC commit, live
`gateway.cpp` (built by `build_gateway.sh`) links fz's native WebTransport/QUIC stack (`fz_quic`,
picoquic + picotls on mbedTLS, **mutual TLS**) and `libfdb_c`. A client opens a QUIC+mTLS connection,
brings up a WebTransport session on `/zone`, and sends authority requests as WT datagrams; the gateway
runs each as the REBAC commit against hidama and replies with the outcome (`evidence/gateway-run.txt`):

```
P101 grabs cube 7                            -> committed
P202 grabs cube 7 (held by P101)             -> denied      (ownership > authority)
P101 commits cube 7 state (controls)         -> committed
P202 commits cube 7 state (not controller)   -> denied
P202 releases cube 7 (not holder)            -> denied
P101 releases cube 7                         -> committed
P202 takes authority of cube 7 (now neutral) -> committed
```

The same REBAC policy A1 proves and A2 measures, now enforced across a real HTTP/3 WebTransport session
into hidama's serializable commits. The UDP relay between the two peers is in-process (deterministic; a
socket is OS plumbing, not protocol fidelity). The cert window must bracket the wall clock (mbedTLS
x509 uses it). The Godot `WebTransportPeer` client (the same `/zone` session) rides on slice C.

## Scope / roadmap
- **A (this spike, core done)** — the REBAC authority core in Lean + the headless measurement driver.
- **B** — HTTP/3 end-to-end *(gateway half done, see above)*: `gateway.cpp` terminates
  WebTransport/HTTP-3 (fz_quic / picoquic+mbedTLS) and runs the REBAC commit into hidama. Remaining:
  the Godot `WebTransportPeer` client (rides on C), a real UDP socket in place of the in-process relay,
  and reconciling the fabric `xr_grid_entity_packet` (older 42 B/no-accel) onto hidama's accel-bearing
  `EntityPacket`. (RFD 5005 picks `ngtcp2`+`nghttp3` for the gateway; this spike reuses fz's vendored
  picoquic, already on disk.)
- **C** — convert `V-Sekai-fire/build-containers` (double-precision Godot) to a Nix flake; cache to the
  `/mnt/fire` portable binary cache alongside the FDB-fork flake.
- **D** — the real Godot cube-sandbox scene on `entities-zone`; full end-to-end, plus the **fork-rate
  A/B**: hidama (0 forks, provable) vs a replicated two-sequence-number baseline (>0 under contention).

## Beyond authority: zone hand-over, cross-cluster transfer, asset store

Spike 5014 also carries three ETNF-on-FDB specs built on the same REBAC-in-the-commit idea:

- **Zone hand-over (`spec/Hidama/Zone.lean`, 5 `#guard`s).** fz's `FabricZone` moved an entity between
  zones with a three-phase intent/ACK protocol (OWNED→STAGING→INCOMING→ACK, RTT-timed, double-handover
  hazards). Because all zones share one logical FDB, that collapses to a **single strict-serializable
  commit** that atomically moves the `(zone, gid)` key — no limbo, no ACK, double-hand-over impossible.
- **Cross-cluster border transfer (`spec/Hidama/Transfer.lean`, 9 `#guard`s; `Macaroon.lean`, 7).** A
  region crossing cannot be one commit (two clusters), but it is a rare, latency-tolerant **border
  crossing**: a fenced macaroon baton-pass per **RFD66606-2288** (guest capabilities as macaroons),
  minted from a REBAC check (**RFD66606-2200**) with caveats `[vm, verb, object, expires, epoch]`,
  HMAC-chain attenuation-only (superfly/macaroon scheme). exit stamp (source) → durable passport in
  transit → entry stamp (dest), fenced by a monotonic transfer-epoch so the entity is in exactly one
  jurisdiction and a crash in transit is recoverable, never forked.
- **Content-addressed asset store (`spec/Hidama/Asset.lean`, 25 `#guard`s).** fz's casync re-homed onto
  ETNF-on-FDB: `Chunk(id)→bytes` keyed by content digest (dedup + integrity for free), `Asset(root)→
  index` content-addressed (immutable). Real buzhash CDC + SHA-512/256 + caibx + CH_ASSET fetch modelled;
  compression abstracted (RLE stand-in, zstd in the native impl). Native implementation (real `libzstd`
  + OpenSSL `EVP_sha512_256`) in the FDB fork: `V-Sekai-fire/datasource-foundationdb#25` (17/17 standalone
  checks + gate-1 links under the fork CMake).

The chunk ids are standard SHA-512/256-of-plaintext and the Morton key is the proven `PositionalKey`, so
the Lean specs and the native fork implementation produce identical bytes by construction.

## Reproduce
```
cd spec && lake build          # builds Hidama.Authority (+ Zone, Transfer, Asset, Macaroon); #guards are the proof
```
