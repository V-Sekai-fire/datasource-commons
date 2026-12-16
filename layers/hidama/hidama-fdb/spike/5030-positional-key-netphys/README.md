# RFD66606-5030 — the Morton PositionalKey keyspace for the netphys authority store

The netphys authority store (spike 5014, `V-Sekai-fire/datasource-foundationdb`) keys its rows
`authKey(tag, zone, gid)` — a tag byte, big-endian zone, big-endian gid. `scaling-consistency.md`
and `hidama-design.md` specify something stronger for the row that stores *where a body is*: the
**positional / Morton (Z-order) `PositionalKey`** keyspace, so single-row commits spread across FDB
storage teams (no hot key) and an area-of-interest query is a range read, while each authority
*decision* stays a single key so contention serializes rather than forks.

`PositionalKey` is already proved as a Lean spec — `domain/spec/Hidama/PositionalKey.lean` (ported
from `V-Sekai-fire/contract-spatial-oracle`, MIT, © K. S. Ernest (iFire) Lee). This spike does not
invent a parallel scheme: it ports that exact encode to one C header, `positional_key.h`, checks it
byte-for-byte against the Lean `#guard` oracle, and proves the three keyspace properties against a
live local fork FDB. That header is the single source of truth the `datasource-foundationdb`
wire-up and the Stage-F island→node placement router both include.

## Question

Is the Morton `PositionalKey` keying sound on three axes: (a) **deterministic Z-order** — body
position → fixed integer grid → interleaved code → key, bit-identical across runs and nodes, or the
distributed sim diverges; (b) **shard-spread** — positional keys spread single-row commits across
storage teams instead of hotspotting one; (c) **AOI locality** — spatial neighbours land
keyspace-adjacent, so one range read serves an area of interest?

## The encode (`positional_key.h` — the thing this spike owns)

Byte-exact with `PositionalKey.lean`:

- `part1by2` / `morton3D` — 30-bit 3D Morton code from three 10-bit axes (x leads each triple), the
  same bit-spread masks the Lean spec pins; `compact1by2` / `morton3DInverse` is the round-trip oracle.
- `normalizeCoord(c, cMin, extent) = (c - cMin) * 1024 / max(extent, 1)`, then `Int.toNat` (negatives
  → 0) and `.min 1023`. **Pure integer, no float.** Lean `Int` division and C integer division both
  truncate toward zero, so the two agree bit-for-bit — this is what makes the code deterministic.
- `posKeyOfCode(zone, code) = encode [beBytes 4 zone, beBytes 4 code]` on the order-preserving tuple
  codec (escape `00`→`00 FF`, terminate `00 01`) — the canonical AOI/range-read key.
- `cellKeyRange` — an octree depth-`d` prefix cell is the one contiguous code interval
  `[base, base + 2^(30-3d))`, read as a single `getRange`.
- `plainAuthKey(tag, zone, gid)` == `datasource-foundationdb` `NetphysKeys.h authKey(...)` exactly
  (so the plain path stays byte-identical), and `posAuthKey(tag, zone, code, gid)` =
  `tag + be32(zone) + be32(code) + be32(gid)` — the positional authority-row form the wire-up uses
  for transform/body rows, ordered by `(zone, code, gid)`.

## Result — PASS on all three axes

### (a) deterministic Z-order — `determinism.cpp` (`evidence/determinism.txt`)

- **Oracle** — reproduces every `#guard` in `PositionalKey.lean`: the four `morton3DInverse ∘ morton3D`
  round-trips, the depth-7 prefix-cell containment (`morton(501,500,500)` in
  `[base, base+codeWidth 7)` of `morton(500,500,500)`), the within-zone code order, and zone dominance.
  The canonical `posKeyOfCode(3,1)` byte layout is asserted against the hand-derived tuple-codec bytes
  `00 ff 00 ff 00 ff 03 00 01 | 00 ff 00 ff 00 ff 01 00 01`.
- **Double-run** — a 200 000-body cloud (fixed integer PRNG, no clock/float) folds to key-digest
  `4c29da9a51b71446` on two independent passes: byte-identical.
- **Opt-invariant** — the same TU built at `-O0` and `-O2` prints the identical `OPTLEVEL_DIGEST`
  (integer-only, so optimization cannot move a bit).

### (b) shard-spread — `shard_spread.cpp` (`evidence/shard_spread.txt`)

A 1000-write tick burst, bucketed over the 2^30 code space (cluster-size-independent mechanism):

| scheme | buckets occupied / 256 | max-bucket fraction |
|---|---|---|
| positional Morton | 251 | **0.010** (uniform) |
| monotonic append log | 1 | **1.000** (one hot shard) |

Live on the 3-process scratch cluster: the burst touches **3** storage processes under positional
keys vs **2** under the monotonic log (`fdb_transaction_get_addresses_for_key`); the populated range
is split into ~100 shards (`fdb_transaction_get_range_split_points`), confirming the keyspace really
is sharded. Absolute fan-out scales with cluster size; the max-bucket-fraction (0.010 vs 1.000) is
the size-independent proof that a monotonic key piles every write on one tail shard and the positional
key does not.

### (c) AOI locality — `aoi.cpp` (`evidence/aoi.txt`)

A 40³ = 64 000-body lattice. A depth-3 octree prefix cell (128 normalized units/axis, W = 2^21 codes)
around the body at (512,512,512) has 125 spatial neighbours. **One** positional range read over
`[posKeyOfCode base, posKeyOfCode base+W)` returns exactly those 125 (recall 1.000, precision 1.000).
The same-width window on a hashed key (FNV-1a of gid, same 30-bit space) returns 125 *unrelated* rows
— recall **0.008** (1/125). A hashed PK scatters neighbours and cannot answer an AOI range read.

## The single-key authority invariant is preserved

This spike changes only how the *positional* rows (transform/body) are keyed. The authority
**decision** rows — `holds` (tag 9), `owner`/`controls` (tag 4), `clock` (tag 5) — keep the single
`authKey(tag, zone, gid)` layout, so two writers still contend on one key and serialize (spike 5014's
zero-forks invariant). The wire-up (`datasource-foundationdb`) applies `posAuthKey` to TF_TAG=10 and
body rows only, config-gated so the plain path is byte-identical when off.

## Reproduce

```
./build.sh            # builds the three harnesses against ~/fdb-fork libfdb_c
./run.sh              # starts a scratch 3-process fork cluster, runs all three axes
```

`build.sh` needs the fork `libfdb_c` + header at `~/fdb-fork` (`hdr/usr/include`). `run.sh` brings up
an isolated scratch cluster on `127.0.0.1:4710-4712` with small shard knobs (it never touches the
weftspun cluster on 4700). The Lean oracle is `domain/spec/Hidama/PositionalKey.lean` — `lake build`
there; its `#guard`s are the proof the C encode is checked against.
