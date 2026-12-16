/-
  Range.lean — the getRange cursor / continuation gate.

  Writes N keys under one subspace (in small commit batches), then scans them back with a
  small per-batch row `limit` so FDB truncates each batch and hands back a `Cursor`. The
  scan is drained across batches purely by resuming from each opaque cursor, and we assert
  every key round-trips exactly once, in ascending order, across MORE THAN ONE batch —
  proving a scan that resumes within FDB's 5 s / 10 MB envelope.

    key:  rng/<zero-padded i>   val: v<i>
-/
import FdbStorage

open Hidama.Adapter.Fdb

/-- Zero-pad to width 6 so lexical key order matches numeric order. -/
def pad (n : Nat) : String :=
  let s := toString n
  String.ofList (List.replicate (6 - min 6 s.length) '0') ++ s

/-- Write `n` keys in commit batches of `batch` (keeps each txn well inside 10 MB). -/
partial def writeAll (db : Db) (n batch : Nat) : IO Unit := do
  let mut i := 0
  while i < n do
    let hi := min n (i + batch)
    let (res, _) ← db.transact (maxAttempts := 5) fun t => do
      for j in [i:hi] do
        t.set s!"rng/{pad j}".toUTF8 s!"v{j}".toUTF8
    match res with
      | .ok => pure ()
      | r => throw (IO.userError s!"write batch [{i},{hi}) commit {repr r}")
    i := hi

/-- Drain `[lo, hi)` by resuming from each cursor, returning all pairs and the batch count. -/
partial def drainCount (t : Txn) (lo hi : ByteArray) (limit : UInt32)
    (acc : Array (ByteArray × ByteArray)) (batches : Nat) :
    IO (Array (ByteArray × ByteArray) × Nat) := do
  let (pairs, cur) ← t.scanBatch lo hi limit
  let acc := acc ++ pairs
  match cur with
    | some nxt => drainCount t nxt hi limit acc (batches + 1)
    | none => pure (acc, batches + 1)

def main (args : List String) : IO Unit := do
  let clusterFile ← match args with
    | path :: _ => pure path
    | [] => throw (IO.userError "usage: fdbrange <cluster-file> [N] [limit]")
  let n := (args[1]?.bind (·.toNat?)).getD 2000
  let limit := (args[2]?.bind (·.toNat?)).getD 100
  initClient
  let db ← Db.open clusterFile
  writeAll db n 500
  -- Fresh handle (a stateless reader) drains the whole subspace across cursor batches.
  let t ← db.begin
  let (rows, batches) ← drainCount t "rng/".toUTF8 "rng0".toUTF8 limit.toUInt32 #[] 0
  -- Independent cross-check: the scanAll convenience drains to the same set.
  let allRows ← t.scanAll "rng/".toUTF8 "rng0".toUTF8 limit.toUInt32
  t.destroy
  db.close
  -- Assertions: count, order+uniqueness, exact round-trip, and real batching (>1).
  let mut ok := rows.size == n && allRows.size == n && batches > 1
  let mut prev : Option (List UInt8) := none
  for i in [0:rows.size] do
    let k := rows[i]!.1
    let expK := s!"rng/{pad i}".toUTF8
    let expV := s!"v{i}".toUTF8
    if k.toList != expK.toList || rows[i]!.2.toList != expV.toList then ok := false
    if prev == some k.toList then ok := false   -- adjacent duplicate
    prev := some k.toList
  if ok then
    IO.println s!"PASS: wrote={n} scanned={rows.size} batches={batches} limit={limit} (scanAll={allRows.size})"
  else
    throw (IO.userError s!"FAIL: wrote={n} scanned={rows.size} scanAll={allRows.size} batches={batches} limit={limit}")
