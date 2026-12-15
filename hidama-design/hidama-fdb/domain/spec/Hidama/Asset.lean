import Hidama.Storage
import Hidama.Tuple
import Hidama.Casync
/-!
# hidama — the content-addressed asset store, full casync model on ETNF-on-FDB (spike 5014)

A faithful port of fz's casync asset layer (`contrib/fz/src/casync`, from entities-godot's
`multiplayer_fabric_asset`) onto hidama's ETNF-on-FoundationDB design — no SQLite, no in-memory
`std::map`. The whole casync pipeline is modelled, not sketched. The hash, the chunker and the caibx
index live in `Hidama/Casync.lean`, shared with the program store; the chunker cuts where desync does:

* **SHA-512/256** (FIPS 180-4) — the real 80-round compression with the `K512` constants and the
  SHA-512/256 IV, 256-bit truncation; validated below against the published `"abc"` test vector. This
  is the chunk id, so the chunk key *is* the content hash: dedup and integrity come for free.
* **buzhash** content-defined chunking — the real desync 48-byte rolling window and 256-entry table
  (`kBuzhashTable`), with the exact cut rule (`len ≥ max`, or `h % discriminator == discriminator-1`,
  clamped to `[min,max]`). The `avg → discriminator` step uses the desync float formula and is shown
  with `#eval` (it is not on the evaluated proof path); tests pass a small explicit discriminator.
* **caibx index** — `caibxWrite`/`caibxParse` with the real `CA_FORMAT_*` magics, the increasing
  end-offset chunk table, and the SHA-512/256 flag + offset-monotonicity + `size ≤ max` checks.
* **compression stage** — casync stores each chunk zstd-compressed and verifies the digest on
  decompress. Reimplementing the zstd bitstream is out of scope for a spec and adds no invariant, so
  the stage is modelled with a real, concrete, invertible transform — **byte RLE** (`rleEnc`/`rleDec`,
  round-trip checked) — explicitly standing in for zstd; the store-compressed → decompress →
  verify-digest path is kept real.
* **CH_ASSET fetch/serve** — `serve` answers `CHUNK_REQUEST` with `CHUNK_REPLY`/`CHUNK_MISSING`, and
  `Fetch` (pending → serve → take+verify → complete) is a deterministic state machine over a message
  list, with the real wire magics and `encodeMsg`/`decodeMsg` round-tripped.

Only the zstd *bitstream format* is deliberately abstracted (as RLE); everything else is the real
algorithm.
-/

namespace Hidama.Asset

open Hidama.Storage (Store)

open Hidama.Casync

/-! ## compression stage — byte RLE standing in for zstd (invertible, round-trip checked) -/

def rleRuns : List UInt8 → List (Nat × UInt8)
  | [] => []
  | b :: rest =>
    match rleRuns rest with
    | (n, c) :: tl => if c == b && n < 255 then (n + 1, c) :: tl else (1, b) :: (n, c) :: tl
    | [] => [(1, b)]

def rleEnc (bs : List UInt8) : List UInt8 :=
  (rleRuns bs).foldr (fun p acc => UInt8.ofNat p.1 :: p.2 :: acc) []

def rleDec : List UInt8 → List UInt8
  | n :: c :: rest => List.replicate n.toNat c ++ rleDec rest
  | _ => []


/-! ## the content-addressed store on ETNF-on-FDB -/

def chunkKey (id : ChunkId) : Key := TupleCodec.encode [[(30 : UInt8)], id]
def assetKey (root : ChunkId) : Key := TupleCodec.encode [[(31 : UInt8)], root]

/-- Store each chunk compressed under its content digest; `Store.set` dedups identical ids. -/
def putChunks (s : Store) : List (List UInt8) → Store
  | [] => s
  | c :: rest =>
    let id := sha512_256 c
    let s := if (Store.get s (chunkKey id)).isSome then s else Store.set s (chunkKey id) (rleEnc c)
    putChunks s rest

/-- **Put** a blob: chunk, store compressed + dedup'd, write the caibx under its root digest. -/
def putBlob (s : Store) (blob : List UInt8) (min avg max disc : Nat) : Store × ChunkId :=
  let spans := chunkSpans blob min max disc
  let s := putChunks s spans
  let caibx := caibxWrite (spans.map (fun c => (sha512_256 c, c.length))) min avg max
  (Store.set s (assetKey (sha512_256 caibx)) caibx, sha512_256 caibx)

/-- Fetch + verify (decompress, digest must equal id, size must match) + concatenate the table. -/
def gather (s : Store) : List (ChunkId × Nat) → Option (List UInt8)
  | [] => some []
  | (id, sz) :: rest =>
    match Store.get s (chunkKey id) with
    | none => none
    | some comp =>
      let plain := rleDec comp
      if sha512_256 plain == id && plain.length == sz then (gather s rest).map (plain ++ ·) else none

/-- **Get** a blob by its root: read the caibx, parse it, then gather + verify its chunks. -/
def getBlob (s : Store) (root : ChunkId) : Option (List UInt8) :=
  match Store.get s (assetKey root) with
  | none => none
  | some caibx => (caibxParse caibx).bind (gather s)

/-! ## CH_ASSET fetch/serve, from `serve` / `Fetch` -/

def CHUNK_REQUEST : UInt32 := 0x51455243
def CHUNK_REPLY : UInt32 := 0x53455243
def CHUNK_MISSING : UInt32 := 0x53494d43

inductive Msg | req (id : ChunkId) | rep (id : ChunkId) (payload : List UInt8) | miss (id : ChunkId)
  deriving BEq

def u32le (v : UInt32) : List UInt8 := (List.range 4).map (fun b => UInt8.ofNat ((v.toNat >>> (b * 8)) % 256))
def getU32le (bs : List UInt8) : UInt32 := UInt32.ofNat ((bs.take 4).reverse.foldl (fun a b => a * 256 + b.toNat) 0)

def encodeMsg : Msg → List UInt8
  | .req id => u32le CHUNK_REQUEST ++ id
  | .rep id p => u32le CHUNK_REPLY ++ id ++ p
  | .miss id => u32le CHUNK_MISSING ++ id

def decodeMsg (bs : List UInt8) : Option Msg :=
  if bs.length < 36 then none
  else
    let magic := getU32le bs
    let id := (bs.drop 4).take 32
    let payload := bs.drop 36
    if magic == CHUNK_REQUEST then (if payload.isEmpty then some (.req id) else none)
    else if magic == CHUNK_MISSING then (if payload.isEmpty then some (.miss id) else none)
    else if magic == CHUNK_REPLY then some (.rep id payload)
    else none

/-- The serving peer answers each `CHUNK_REQUEST` from its store (reply, or missing). -/
def serve (s : Store) : List Msg → List Msg
  | [] => []
  | (.req id) :: rest =>
    (match Store.get s (chunkKey id) with | some comp => Msg.rep id comp | none => Msg.miss id) :: serve s rest
  | _ :: rest => serve s rest

structure Fetch where
  table : List (ChunkId × Nat)
  loc : Store
  err : Bool

def Fetch.init (caibx : List UInt8) : Option Fetch :=
  (caibxParse caibx).map (fun t => { table := t, loc := [], err := false })

/-- Requests for chunks not yet held locally. -/
def Fetch.pending (f : Fetch) : List Msg :=
  f.table.filterMap (fun p => if (Store.get f.loc (chunkKey p.1)).isSome then none else some (Msg.req p.1))

/-- Take replies: a `CHUNK_MISSING`, or a reply failing the digest verify, fails the fetch. -/
def Fetch.take (f : Fetch) : List Msg → Fetch
  | [] => f
  | (.rep id comp) :: rest =>
    if sha512_256 (rleDec comp) == id then Fetch.take { f with loc := Store.set f.loc (chunkKey id) comp } rest
    else { f with err := true }
  | (.miss _) :: _ => { f with err := true }
  | _ :: rest => Fetch.take f rest

def Fetch.complete (f : Fetch) : Bool := f.table.all (fun p => (Store.get f.loc (chunkKey p.1)).isSome)
def fetchRound (f : Fetch) (peer : Store) : Fetch := f.take (serve peer f.pending)
def Fetch.result (f : Fetch) : Option (List UInt8) := if f.err then none else gather f.loc f.table

-- ── controls ─────────────────────────────────────────────────────────────────────────────────────

-- SHA-512/256 NIST/FIPS 180-4 test vectors (empty, "abc", and the 112-byte two-block message that
-- straddles the length word — catches padding/block-count bugs).
#guard sha512_256 "".toUTF8.toList ==
  [0xc6,0x72,0xb8,0xd1, 0xef,0x56,0xed,0x28, 0xab,0x87,0xc3,0x62, 0x2c,0x51,0x14,0x06,
   0x9b,0xdd,0x3a,0xd7, 0xb8,0xf9,0x73,0x74, 0x98,0xd0,0xc0,0x1e, 0xce,0xf0,0x96,0x7a]
#guard sha512_256 "abc".toUTF8.toList ==
  [0x53,0x04,0x8e,0x26, 0x81,0x94,0x1e,0xf9, 0x9b,0x2e,0x29,0xb7, 0x6b,0x4c,0x7d,0xab,
   0xe4,0xc2,0xd0,0xc6, 0x34,0xfc,0x6d,0x46, 0xe0,0xe2,0xf1,0x31, 0x07,0xe7,0xaf,0x23]
#guard sha512_256 ("abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu").toUTF8.toList ==
  [0x39,0x28,0xe1,0x84, 0xfb,0x86,0x90,0xf8, 0x40,0xda,0x39,0x88, 0x12,0x1d,0x31,0xbe,
   0x65,0xcb,0x9d,0x3e, 0xf8,0x3e,0xe6,0x14, 0x6f,0xea,0xc8,0x61, 0xe1,0x9b,0x56,0x3a]
-- Chunker self-consistency golden (real min/avg/max): a sub-16 KiB input never reaches `min`, so it
-- is exactly one span = the whole input, whose id is the NIST SHA-512/256 — anchoring chunk → id to
-- the vectors above. (A static desync .caibx hex diff remains the independent true-golden gate.)
#guard chunkSpans "abc".toUTF8.toList 16384 262144 49535 == ["abc".toUTF8.toList]
#guard (chunkSpans "abc".toUTF8.toList 16384 262144 49535).map sha512_256 == [sha512_256 "abc".toUTF8.toList]
-- The compression stage is invertible (the zstd stand-in's round-trip law).
#guard rleDec (rleEnc [5,5,5,7,7,7,7]) == [5,5,5,7,7,7,7]
#guard (rleEnc [9,9,9]).length < ([9,9,9] : List UInt8).length * 2  -- it actually compresses runs

private def P : List UInt8 := (List.range 100).map fun index => UInt8.ofNat (index * 37 + 11)
private def A : List UInt8 := P ++ [0xAA,0xBB,0xCC]
private def B : List UInt8 := P ++ [0xDD,0xEE]
private def spansA : List (List UInt8) := chunkSpans A 48 64 4
private def spansB : List (List UInt8) := chunkSpans B 48 64 4

-- The buzhash chunker partitions the blob (nothing added or lost).
#guard spansA.flatten == A
-- Content-defined boundaries: A and B share the same first chunk (determined by the common prefix).
#guard spansA.head! == spansB.head!
-- Round-trip through the full pipeline: chunk → hash → compress → caibx → parse → decompress → verify.
#guard (let (s, r) := putBlob [] A 48 56 64 4; getBlob s r == some A)
#guard (let (s, r) := putBlob [] B 48 56 64 4; getBlob s r == some B)
-- Content-addressing invariant: every stored chunk decompresses to content whose digest is its key.
#guard (let (s, _) := putBlob [] A 48 56 64 4
        spansA.all (fun c => match Store.get s (chunkKey (sha512_256 c)) with
                             | some comp => rleDec comp == c && sha512_256 (rleDec comp) == sha512_256 c
                             | none => false))
-- Integrity: tampering a stored chunk makes the read fail — never returns corrupt bytes.
#guard (let (s, r) := putBlob [] A 48 56 64 4
        getBlob (Store.set s (chunkKey (sha512_256 spansA.head!)) (rleEnc [0x00])) r == none)
-- Dedup: A and B together yield more chunk-instances than distinct ids (the shared chunk stored once).
private def nubF [BEq α] : Nat → List α → List α
  | 0, _ => []
  | _ + 1, [] => []
  | fuel + 1, a :: t => a :: nubF fuel (t.filter (· != a))
private def distinctIds (xs : List (List UInt8)) : Nat := (nubF xs.length (xs.map sha512_256)).length
#guard distinctIds (spansA ++ spansB) < spansA.length + spansB.length
#guard (let s := (putBlob (putBlob [] A 48 56 64 4).1 B 48 56 64 4).1
        (Store.get s (chunkKey (sha512_256 spansA.head!))).isSome)

-- caibx index round-trips (header magics, increasing offsets, sizes).
#guard (let t := spansA.map (fun c => (sha512_256 c, c.length))
        caibxParse (caibxWrite t 48 56 64) == some t)
-- A non-caibx blob is rejected.
#guard (caibxParse [0,1,2,3] == none)

-- CH_ASSET wire round-trips for every message kind.
private def anId : ChunkId := sha512_256 [1,2,3]
#guard decodeMsg (encodeMsg (Msg.req anId)) == some (Msg.req anId)
#guard decodeMsg (encodeMsg (Msg.miss anId)) == some (Msg.miss anId)
#guard decodeMsg (encodeMsg (Msg.rep anId [9,9,9])) == some (Msg.rep anId [9,9,9])

-- Fetch against a complete peer reassembles the blob in one round; no error.
#guard (let (peer, root) := putBlob [] A 48 56 64 4
        match Store.get peer (assetKey root), Fetch.init (Store.get peer (assetKey root)).get! with
        | some _, some f0 =>
            let f1 := fetchRound f0 peer
            f1.complete && !f1.err && f1.result == some A
        | _, _ => false)
-- Fetch against a peer missing a chunk fails cleanly (the CHUNK_MISSING path).
#guard (let (peer, root) := putBlob [] A 48 56 64 4
        match Fetch.init (Store.get peer (assetKey root)).get! with
        | some f0 =>
            let holed := Store.clear peer (chunkKey (sha512_256 spansA.head!))
            (fetchRound f0 holed).err
        | none => false)
-- A corrupt CHUNK_REPLY is rejected by the digest verify.
#guard (let (peer, root) := putBlob [] A 48 56 64 4
        match Fetch.init (Store.get peer (assetKey root)).get! with
        | some f0 => (f0.take [Msg.rep (sha512_256 spansA.head!) (rleEnc [0xEE])]).err
        | none => false)

end Hidama.Asset
