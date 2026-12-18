/-
  SplitRecord.lean — the Record-Layer "split records" pattern over the Storage port.

  A record value larger than FDB's ~100 KB value limit is stored across CONTIGUOUS
  keys; get transparently reassembles; the whole put/get is one transaction. This is
  a LAYER over the `Txn` get/set/clear/getRange primitives (FdbStorage) — it never
  changes their raw semantics.

  Scheme for a record at key K (threshold = SPLIT_THRESHOLD, default 80 KiB):
    - value.size ≤ threshold → stored AS-IS at exactly K (one plain key; unchanged
      behavior, so every existing get still works).
    - value.size > threshold → NOTHING at K; chunks of `threshold` bytes at
      K ++ 0x00 ++ be4(i) for i = 0,1,… The 0x00 separator opens a sub-range
      [K++0x00, K++0x01) that holds exactly the chunks, and the 4-byte big-endian
      index is order-preserving, so a range read returns the chunks IN ORDER and
      concatenation reassembles the value.
  A reader distinguishes the two cases by key existence: a value present at K is the
  whole (single) record; if K is absent, the chunks in [K++0x00, K++0x01) are the
  record. These are disjoint — a split record has no value at K — so the two forms
  never collide and a single small record stays a single plain key.

  One record fits one transaction here: FDB's ~10 MB txn limit bounds a record to the
  low-MB range (a multi-hundred-KB record is fine); cross-transaction records are a
  later continuation concern, deliberately out of scope.
-/
import FdbStorage

namespace Hidama.Adapter.Fdb.SplitRecord

open Hidama.Adapter.Fdb

/-- Default SPLIT_THRESHOLD: 80 KiB, safely under FDB's ~100 KB value limit. -/
def defaultThreshold : Nat := 81920

/-- Order-preserving 4-byte big-endian chunk index (≤ 2³² chunks). -/
def be4 (n : Nat) : ByteArray :=
  ByteArray.mk #[(n >>> 24).toUInt8, (n >>> 16).toUInt8, (n >>> 8).toUInt8, n.toUInt8]

/-- Inclusive lower / exclusive upper bound of K's chunk sub-range: [K++0x00, K++0x01). -/
def splitLo (k : ByteArray) : ByteArray := k.push 0
def splitHi (k : ByteArray) : ByteArray := k.push 1

/-- Key of chunk `i` of the record at `k`. -/
def chunkKey (k : ByteArray) (i : Nat) : ByteArray := (splitLo k) ++ be4 i

/-- Number of `threshold`-sized chunks needed for `size` bytes (≥ 1). -/
def chunkCount (size threshold : Nat) : Nat :=
  if size ≤ threshold then 1 else (size + threshold - 1) / threshold

/-- Remove every physical key of the record at `k` (the plain key and any chunks),
    so a put over either prior form leaves no stale bytes. Discovers chunk keys by a
    range read since the port has no clear-range primitive. -/
def clearRecord (t : Txn) (k : ByteArray) : IO Unit := do
  t.clear k
  let chunks ← t.scanAll (splitLo k) (splitHi k)
  for kv in chunks do
    t.clear kv.1

/-- Store `v` at `k`: one plain key when it fits, otherwise contiguous chunks.
    Clears any prior representation first, so overwrites never leave stale chunks. -/
def putRecord (t : Txn) (k v : ByteArray) (threshold : Nat := defaultThreshold) : IO Unit := do
  clearRecord t k
  if v.size ≤ threshold then
    t.set k v
  else
    let n := chunkCount v.size threshold
    for i in [0:n] do
      let start := i * threshold
      let stop := min v.size (start + threshold)
      t.set (chunkKey k i) (v.extract start stop)

/-- Read the record at `k`, transparently reassembling a split one by concatenating
    its chunks in key order. `none` when no plain key and no chunks exist. -/
def getRecord (t : Txn) (k : ByteArray) : IO (Option ByteArray) := do
  match ← t.get k with
  | some v => pure (some v)                       -- plain key present ⇒ single record
  | none =>
    let chunks ← t.scanAll (splitLo k) (splitHi k)
    if chunks.isEmpty then pure none
    else pure (some (chunks.foldl (fun acc kv => acc ++ kv.2) ByteArray.empty))

/-- Every physical key the record at `k` occupies, in order: the plain key if present,
    else its chunk keys. For tests / introspection of the stored layout. -/
def recordKeys (t : Txn) (k : ByteArray) : IO (Array ByteArray) := do
  let head ← (if (← t.get k).isSome then pure #[k] else pure #[])
  let chunks ← t.scanAll (splitLo k) (splitHi k)
  pure (head ++ chunks.map (·.1))

end Hidama.Adapter.Fdb.SplitRecord
