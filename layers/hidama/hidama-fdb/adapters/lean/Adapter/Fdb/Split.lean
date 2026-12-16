/-
  Split.lean — the split-records gate (M1 large-record pattern).

  Against a real throwaway FDB, exercises SplitRecord.putRecord / getRecord over the
  FdbStorage port and asserts the Record-Layer split invariants:
    - a record ≤ threshold is stored at exactly ONE plain key, reads back byte-identical;
    - a 250 KB record is stored across MULTIPLE contiguous chunk keys, reads back
      byte-identical, and the chunk keys are exactly K++0x00++be4(0..n-1) in order;
    - the boundary sizes (threshold, threshold+1) land on 1 and 2 keys respectively.
  Physical keys are counted through the port (recordKeys), and the shell wrapper
  independently shows the stored layout via `fdbcli getrange`.

  Takes the throwaway cluster-file path as its one argument. NEVER point at weftspun-fdb.
-/
import FdbStorage
import SplitRecord

open Hidama.Adapter.Fdb
open Hidama.Adapter.Fdb.SplitRecord

/-- Deterministic pseudo-random bytes (LCG) so a failure is reproducible. -/
def prng (seed n : Nat) : ByteArray := Id.run do
  let mut s := seed % 2147483647
  let mut out := ByteArray.empty
  for _ in [0:n] do
    s := (s * 1103515245 + 12345) % 2147483648
    out := out.push (s >>> 16).toUInt8
  pure out

def bytesEq (a b : ByteArray) : Bool := a.toList == b.toList

/-- Expected chunk count for a value of `size` at `threshold`. -/
def expectedChunks (size threshold : Nat) : Nat :=
  if size ≤ threshold then 1 else (size + threshold - 1) / threshold

/-- Keys the chunks of `k` must occupy, in order, for a split of `n` chunks. -/
def expectedChunkKeys (k : ByteArray) (n : Nat) : Array ByteArray :=
  (Array.range n).map (chunkKey k)

structure Outcome where
  tag : String
  size : Nat
  keys : Nat
  roundTrips : Bool
  layoutOk : Bool
  deriving Inhabited

/-- Put `v` at `k` under `threshold`, commit, then read back on a fresh txn and
    inspect the physical key layout. Returns the gate numbers for `k`. -/
def scenario (db : Db) (tag : String) (k v : ByteArray) (threshold : Nat) : IO Outcome := do
  let (res, _) ← db.transact (maxAttempts := 5) fun t => putRecord t k v threshold
  match res with
    | .ok => pure ()
    | r => throw (IO.userError s!"{tag}: put commit {repr r}")
  let t ← db.begin
  let got ← getRecord t k
  let keys ← recordKeys t k
  t.destroy
  let rt := match got with | some g => bytesEq g v | none => false
  -- Layout: single ⇒ exactly [k]; split ⇒ exactly the contiguous chunk keys, in order.
  let want := if v.size ≤ threshold then #[k] else expectedChunkKeys k (expectedChunks v.size threshold)
  let layoutOk := keys.size == want.size &&
    (Array.range keys.size).all (fun i => bytesEq keys[i]! want[i]!)
  pure { tag, size := v.size, keys := keys.size, roundTrips := rt, layoutOk }

def report (o : Outcome) : String :=
  s!"  {o.tag}: size={o.size}B keys={o.keys} roundTrip={o.roundTrips} layout={o.layoutOk}"

def main (args : List String) : IO Unit := do
  let clusterFile ← match args with
    | path :: _ => pure path
    | [] => throw (IO.userError "usage: fdbsplit <cluster-file>")
  let threshold := 81920        -- 80 KiB, the production SPLIT_THRESHOLD
  initClient
  let db ← Db.open clusterFile
  let base := "split/".toUTF8
  let os ← #[
      ("small",  base ++ "A".toUTF8, prng 1 100),
      ("large",  base ++ "B".toUTF8, prng 2 256000),
      ("at",     base ++ "C".toUTF8, prng 3 threshold),
      ("at+1",   base ++ "D".toUTF8, prng 4 (threshold + 1))
    ].mapM (fun (tag, k, v) => scenario db tag k v threshold)
  db.close
  for o in os do IO.println (report o)
  -- Independent per-scenario expectations the gate enforces.
  let allRt := os.all (·.roundTrips)
  let allLayout := os.all (·.layoutOk)
  let smallOne := (os[0]!).keys == 1
  let largeMulti := (os[1]!).keys == expectedChunks 256000 threshold && (os[1]!).keys > 1
  let atOne := (os[2]!).keys == 1
  let at1Two := (os[3]!).keys == 2
  if allRt && allLayout && smallOne && largeMulti && atOne && at1Two then
    IO.println s!"GATE PASS: small=1key large={ (os[1]!).keys }keys at=1key at+1=2keys; all round-trips byte-identical"
  else
    throw (IO.userError s!"GATE FAIL: rt={allRt} layout={allLayout} small1={smallOne} largeMulti={largeMulti} at1={atOne} at+1=2={at1Two}")
