import Hidama.Storage
import Hidama.EntityPacket
import Hidama.EntityEtnf
import Hidama.EntityOps
import Hidama.Hlc
/-!
# hidama — the tick-commit as a strict-serializable transaction (spike 5013, M2)

`EntityOps.commitTick` applies the M2 tick-commit to a `Store`. This models the same commit as a
**transaction**, which is how the Flow actor (5011) runs it: begin on a base snapshot, **tracked-read**
the `Owner` (the REBAC authority tuple, RFD 2200) and `Clock` (the version), write
`Transform`/`Motion`/`Clock` and move the positional index, then commit against the *live* store. The
read-set makes the commit **strictly serializable**: if a concurrent writer changed `Owner` or
`Clock` since the snapshot, the commit **conflicts** and must retry — the store is the referee, the
authority check is *inside* the serializable commit, and it stays a single-row write (no batching).
-/

namespace Hidama.CommitTxn

open Hidama.Storage (Store Txn txnBegin)
open Hidama.EntityEtnf (Ent key transformVal motionVal u32le beBytes)
open Hidama.EntityOps (posIndexKey codeOfPos)

/-- The result of a tick-commit transaction. -/
inductive Outcome
  | denied            -- the writer does not hold the Owner authority: the write is refused
  | overflow          -- the HLC counter would overflow (the node must wait, not wrap)
  | conflict          -- a concurrent write moved the Owner/Clock read-set: retry (OCC)
  | committed (s : Store)
  deriving Repr

/-- `Clock` value (the two HLC components) for a packed wire clock. -/
private def clockVal (hlc : UInt64) : Val :=
  let h := Hlc.unpack hlc; beBytes 6 h.l ++ beBytes 2 h.c

/-- The authoritative single-row tick-commit for `(zone, gid)` by `writer` at physical time `pt`,
    as a strict-serializable transaction against `live` with `base` as the read snapshot. -/
def commitTickTxn (base live : Store) (zone gid writer : UInt32)
    (newPos : Int64 × Int64 × Int64) (newRot newVel newAccel : Int16 × Int16 × Int16)
    (pt : Nat) : Outcome :=
  match EntityEtnf.read base zone gid with
  | none => .denied
  | some old =>
    if old.owner != writer then .denied
    else match Hlc.send (Hlc.unpack old.hlc) pt with
      | none => .overflow
      | some h' =>
        -- the serialization point: track the Owner (authority) and Clock (version) reads
        let t0 := txnBegin base
        let (_, t1) := Txn.read t0 (key .owner zone gid)
        let (_, t2) := Txn.read t1 (key .clock zone gid)
        let new : Ent :=
          { old with posUm := newPos, rot := newRot, vel := newVel, accel := newAccel, hlc := h'.pack }
        let t3 := Txn.set t2 (key .transform zone gid) (transformVal new)
        let t4 := Txn.set t3 (key .motion zone gid) (motionVal new)
        let t5 := Txn.set t4 (key .clock zone gid) (clockVal new.hlc)
        let t6 := Txn.clear t5 (posIndexKey zone (codeOfPos old.posUm) gid.toNat)
        let t7 := Txn.set t6 (posIndexKey zone (codeOfPos new.posUm) gid.toNat) (u32le gid)
        match Txn.commit t7 live with
        | (.ok, s') => .committed s'
        | (.conflict, _) => .conflict
        | (.commitUnknown, _) => .conflict

-- ── controls ──────────────────────────────────────────────────────────────────────────────────

private def mkEnt (owner : UInt32) (p : Int64 × Int64 × Int64) (hlc : UInt64) : Ent :=
  { cls := .avatar, owner := owner, posUm := p, rot := (0,0,0), vel := (0,0,0), accel := (0,0,0),
    hlc := hlc, subIndex := 0, payload := List.replicate EntityPacket.PAYLOAD_LEN 0 }

private def base5 : Store :=
  EntityOps.assertEntity [] 1 5 (mkEnt 7 (100,100,100) (Hlc.pack ⟨1000, 0⟩))
/-- A live store where a concurrent writer has taken ownership (owner 8, not 7). -/
private def liveOwner8 : Store :=
  EntityOps.assertEntity [] 1 5 (mkEnt 8 (100,100,100) (Hlc.pack ⟨1000, 0⟩))

-- No concurrent change: the owner's commit lands, moving pos and advancing the clock to ⟨1000,1⟩.
#guard (match commitTickTxn base5 base5 1 5 7 (200,100,100) (0,0,0) (0,0,0) (0,0,0) 1000 with
        | .committed s' => match EntityEtnf.read s' 1 5 with
          | some e => e.posUm == ((200,100,100) : Int64 × Int64 × Int64) && e.hlc == Hlc.pack ⟨1000, 1⟩
          | none => false
        | _ => false)
-- A non-owner is refused (REBAC), not merely conflicted.
#guard (match commitTickTxn base5 base5 1 5 99 (200,100,100) (0,0,0) (0,0,0) (0,0,0) 1000 with
        | .denied => true | _ => false)
-- A concurrent owner change since the snapshot conflicts (strict serializability).
#guard (match commitTickTxn base5 liveOwner8 1 5 7 (200,100,100) (0,0,0) (0,0,0) (0,0,0) 1000 with
        | .conflict => true | _ => false)

end Hidama.CommitTxn
