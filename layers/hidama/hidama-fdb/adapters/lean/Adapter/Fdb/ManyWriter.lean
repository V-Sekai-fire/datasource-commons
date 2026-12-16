/-
  ManyWriter.lean — the many-writer gate.

  K (≥8) concurrent writers, each a stateless instance (its own db handle), issue
  distinct-key single-row commits. Distinct keys to distinct rows never conflict, so
  FDB serializes them without OCC retry — the 400K-on-one-database claim in miniature.
  Afterward a fresh handle range-reads the whole subspace and asserts every tuple is
  present exactly once (none lost, none duplicated), i.e. strongly consistent.

  Keys carry a hashed spread segment so sequential writes do not hotspot one storage
  team (the "avoid monotonic keys" rule); the trailing writer/seq keeps them distinct.
    mw/<spread>/<writer>/<seq> = <writer>|<seq>
-/
import FdbStorage

open Hidama.Adapter.Fdb

/-- Cheap multiplicative hash → hex, to scatter keys across the keyspace. -/
def spread (w s : Nat) : String :=
  String.ofList (Nat.toDigits 16 ((w * 2654435761 + s * 40503 + 1) % 65536))

/-- FDB range results are sorted, so a duplicate key would be adjacent. -/
def hasAdjDup (rows : Array (ByteArray × ByteArray)) : Bool := Id.run do
  let mut prev : Option (List UInt8) := none
  for kv in rows do
    let k := kv.1.toList
    if prev == some k then return true
    prev := some k
  return false

/-- One writer: `n` distinct single-row commits; returns (commits, conflict retries). -/
def runWriter (clusterFile : String) (w n : Nat) : IO (Nat × Nat) := do
  let db ← Db.open clusterFile
  let mut oks := 0
  let mut retries := 0
  for s in [0:n] do
    let key := s!"mw/{spread w s}/{w}/{s}".toUTF8
    let val := s!"{w}|{s}".toUTF8
    let (res, rt) ← db.transact (maxAttempts := 5) (fun t => t.set key val)
    retries := retries + rt
    match res with
      | .ok => oks := oks + 1
      | r => throw (IO.userError s!"writer {w} seq {s}: commit {repr r}")
  db.close
  pure (oks, retries)

def main (args : List String) : IO Unit := do
  let clusterFile ← match args with
    | path :: _ => pure path
    | [] => throw (IO.userError "usage: fdbmanywriter <cluster-file> [K] [N]")
  let k := (args[1]?.bind (·.toNat?)).getD 16
  let n := (args[2]?.bind (·.toNat?)).getD 64
  initClient
  -- Launch K writers on dedicated threads; FDB serializes their commits.
  let tasks ← (List.range k).mapM fun w =>
    IO.asTask (runWriter clusterFile w n) .dedicated
  let results ← tasks.mapM (fun t => IO.wait t)
  let mut totalOk := 0
  let mut totalRetries := 0
  for r in results do
    match r with
      | .ok (o, rt) => totalOk := totalOk + o; totalRetries := totalRetries + rt
      | .error e => throw e
  -- Verify via a fresh stateless handle: the whole subspace, exactly once.
  let db ← Db.open clusterFile
  let t ← db.begin
  let rows ← t.scanAll "mw/".toUTF8 "mw0".toUTF8
  t.destroy
  db.close
  let expected := k * n
  let dup := hasAdjDup rows
  if totalOk == expected && rows.size == expected && !dup then
    IO.println s!"PASS: writers={k} commits={totalOk} rows={rows.size} dup={dup} retries(1020)={totalRetries}"
  else
    throw (IO.userError s!"FAIL: expected={expected} commits={totalOk} rows={rows.size} dup={dup} retries={totalRetries}")
