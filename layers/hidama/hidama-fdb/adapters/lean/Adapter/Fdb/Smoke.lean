/-
  Smoke.lean — end-to-end check of the Lean <-> C <-> FoundationDB FFI seam.

  One round trip against a real FDB through the FdbStorage adapter: init → open →
  begin → set → commit → fresh begin → get, asserting the value reads back. Takes
  the throwaway cluster-file path as its one argument.
-/
import FdbStorage

open Hidama.Adapter.Fdb

def main (args : List String) : IO Unit := do
  let clusterFile ← match args with
    | path :: _ => pure path
    | [] => throw (IO.userError "usage: fdbsmoke <cluster-file>")
  let key := "rl/smoke/k".toUTF8
  let val := "hello".toUTF8
  initClient
  let db ← Db.open clusterFile
  let wtxn ← db.begin
  wtxn.set key val
  match ← wtxn.commit with
  | .ok => pure ()
  | r => throw (IO.userError s!"commit not ok: {repr r}")
  let rtxn ← db.begin
  match ← rtxn.get key with
  | some got =>
    let gotStr := String.fromUTF8! got
    if gotStr == "hello" then
      IO.println s!"PASS: round-trip rl/smoke/k = \"{gotStr}\""
    else
      throw (IO.userError s!"round-trip mismatch: got \"{gotStr}\"")
  | none => throw (IO.userError "round-trip mismatch: key absent")
