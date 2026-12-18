/-
  Statelessness.lean — the smoke / statelessness gate.

  Two independent db handles to the SAME throwaway cluster model two stateless
  instances. Handle A writes a tuple AND its secondary-index entry in ONE
  transaction; handle B (a separate open) reads both back — the primary by point
  get, the index by a range read over the index subspace. All state lives in FDB,
  so a second handle sees A's commit with no shared in-process state.

  Key layout (a Record-Layer-style subspace; the real codec uses the tuple layer):
    primary:  game/player/P/<pk>            = <tuple bytes>
    index:    game/player/I/name/<val>/<pk> = <empty>
-/
import FdbStorage

open Hidama.Adapter.Fdb

def main (args : List String) : IO Unit := do
  let clusterFile ← match args with
    | path :: _ => pure path
    | [] => throw (IO.userError "usage: fdbstateless <cluster-file>")
  initClient
  -- Two stateless instances: independent handles onto one logical store.
  let a ← Db.open clusterFile
  let b ← Db.open clusterFile
  let pkKey := "game/player/P/p0001".toUTF8
  let tuple := "p0001|alice|42".toUTF8
  let idxKey := "game/player/I/name/alice/p0001".toUTF8
  -- One transaction via A: tuple + index entry commit together (always consistent).
  let t ← a.begin
  t.set pkKey tuple
  t.set idxKey ByteArray.empty
  match ← t.commit with
    | .ok => pure ()
    | r => throw (IO.userError s!"A commit not ok: {repr r}")
  t.destroy
  -- Read back via B.
  let r ← b.begin
  let gotTuple ← r.get pkKey
  let (idxPairs, more) ← r.getRange "game/player/I/".toUTF8 "game/player/I0".toUTF8
  r.destroy
  a.close
  b.close
  -- Assertions.
  let tupleOk := gotTuple.map (·.toList) == some tuple.toList
  let idxOk := idxPairs.size == 1 && idxPairs[0]!.1.toList == idxKey.toList
  unless tupleOk do
    throw (IO.userError s!"tuple read-back mismatch via handle B: {repr (gotTuple.map String.fromUTF8!)}")
  unless idxOk do
    throw (IO.userError s!"index read-back mismatch: size={idxPairs.size} more={more}")
  IO.println s!"PASS: handle B read tuple \"{String.fromUTF8! (gotTuple.getD .empty)}\" and 1 index entry \"{String.fromUTF8! idxPairs[0]!.1}\""
