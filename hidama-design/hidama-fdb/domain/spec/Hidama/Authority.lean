import Hidama.Storage
import Hidama.Tuple
import Hidama.EntityPacket
import Hidama.EntityEtnf
import Hidama.Hlc
import Hidama.CommitTxn
/-!
# hidama — REBAC authority for networked-physics objects (spike 5014, M2)

The networked-physics test case (Meta's Oculus cube-sandbox) needs **authority over an object to
pass between players**: on a grab, on a throw into someone's stack, and recursively through
collisions. That sample arbitrates it with two per-object sequence numbers and a host, and is only
*eventually* consistent — authority can transiently fork and is fixed by corrections. hidama
expresses the same thing as **REBAC relations checked inside the strict-serializable commit**
(RFD 2200), so authority never forks: the store is the referee.

Two relations on a `(zone, gid)` object, in the vocabulary of the stack's ReBAC model
(`entities-lean-rebac` `Rebac/core/ReBAC.lean`: Action observe/interact/modify, ranked relations —
reused in spirit, not imported, to keep this CI package Mathlib-free):

* **controls** — the right to *simulate and commit* the object's state. This **is** the existing
  `Owner` tuple (`EntityEtnf.owner`); `CommitTxn` already allows a state commit iff `writer ==`
  controls. Authority is *takeable* (throw-into-stack), so `controls` may move between players.
* **holds** — an *exclusive grab*, a satellite relation present-iff grabbed. "Ownership is stronger
  than authority": while a player **holds** an object, no other player may take `holds` **or**
  `controls`. Release drops `holds` and hands `controls` back to the server: the server simulates a
  thrown object, so the thrower keeps no authority over it.

The policy is one predicate — a take is denied iff the object is held by *another* player — checked
against the tracked read-set, so concurrent grabs serialize: exactly one commits, the rest conflict
(the `#guard`s below). That is "zero authority forks by construction".
-/

namespace Hidama.Authority

open Hidama.Storage (Store Txn txnBegin)
open Hidama.EntityEtnf (key u32le beBytes)
open Hidama.CommitTxn (Outcome)

/-- `holds` satellite subspace tag — distinct from the seven `EntityEtnf.Rel` tags (1–7) and the
    positional index (`EntityOps.posIdxTag` = 8). -/
def holdsTag : UInt8 := 9

def holdsKey (zone gid : UInt32) : Key :=
  TupleCodec.encode [[holdsTag], beBytes 4 zone.toNat, beBytes 4 gid.toNat]

/-- The current holder of `(zone, gid)`, or `none` when the satellite is absent (not grabbed). -/
def readHolds (s : Store) (zone gid : UInt32) : Option UInt32 :=
  match Store.get s (holdsKey zone gid) with
  | some v => some (EntityPacket.getU32 v.toArray 0)
  | none => none

/-- The REBAC policy: a take (grab or authority) is **denied** iff *another* player holds the
    object. This one predicate is the whole "ownership stronger than authority" rule. -/
def blockedBy (holder : Option UInt32) (taker : UInt32) : Bool :=
  match holder with
  | some h => h != taker
  | none => false

/-- **Grab** `(zone, gid)` for `taker` at physical time `pt`: take the exclusive `holds` relation
    (and `controls`, since a grab takes authority). Denied if another player holds it; the tracked
    `Holds`/`Owner`/`Clock` reads make concurrent grabs serialize — exactly one commits. -/
def grabTxn (base live : Store) (zone gid taker : UInt32) (pt : Nat) : Outcome :=
  match EntityEtnf.read base zone gid with
  | none => .denied
  | some old =>
    if blockedBy (readHolds base zone gid) taker then .denied
    else match Hlc.send (Hlc.unpack old.hlc) pt with
      | none => .overflow
      | some h' =>
        let t0 := txnBegin base
        let (_, t1) := Txn.read t0 (holdsKey zone gid)
        let (_, t2) := Txn.read t1 (key .owner zone gid)
        let (_, t3) := Txn.read t2 (key .clock zone gid)
        let t4 := Txn.set t3 (holdsKey zone gid) (u32le taker)
        let t5 := Txn.set t4 (key .owner zone gid) (u32le taker)
        let t6 := Txn.set t5 (key .clock zone gid) (beBytes 6 h'.l ++ beBytes 2 h'.c)
        match Txn.commit t6 live with
        | (.ok, s') => .committed s'
        | _ => .conflict

/-- **Take authority** of `(zone, gid)` for `taker` without grabbing — a thrown object taking over a
    neutral or merely-controlled one (the collision ricochet). Denied if another player **holds** it
    (held authority cannot be stolen); otherwise `controls` moves. `Holds` is tracked but not
    written, so a later grab can still take the object from `taker`. -/
def takeAuthorityTxn (base live : Store) (zone gid taker : UInt32) (pt : Nat) : Outcome :=
  match EntityEtnf.read base zone gid with
  | none => .denied
  | some old =>
    if blockedBy (readHolds base zone gid) taker then .denied
    else match Hlc.send (Hlc.unpack old.hlc) pt with
      | none => .overflow
      | some h' =>
        let t0 := txnBegin base
        let (_, t1) := Txn.read t0 (holdsKey zone gid)
        let (_, t2) := Txn.read t1 (key .owner zone gid)
        let (_, t3) := Txn.read t2 (key .clock zone gid)
        let t4 := Txn.set t3 (key .owner zone gid) (u32le taker)
        let t5 := Txn.set t4 (key .clock zone gid) (beBytes 6 h'.l ++ beBytes 2 h'.c)
        match Txn.commit t5 live with
        | (.ok, s') => .committed s'
        | _ => .conflict

/-- The server authority's player id: the `controls` of an object no player controls. -/
def SERVER : UInt32 := 0

/-- **Release** the grab on `(zone, gid)`: only the current holder may. `holds` is cleared and
    `controls` goes back to the server, which simulates the thrown object from here; the same
    `Holds`/`Owner`/`Clock` read set as a grab. -/
def releaseTxn (base live : Store) (zone gid player : UInt32) (pt : Nat) : Outcome :=
  match EntityEtnf.read base zone gid with
  | none => .denied
  | some old =>
    if readHolds base zone gid != some player then .denied
    else match Hlc.send (Hlc.unpack old.hlc) pt with
      | none => .overflow
      | some h' =>
        let t0 := txnBegin base
        let (_, t1) := Txn.read t0 (holdsKey zone gid)
        let (_, t2) := Txn.read t1 (key .owner zone gid)
        let (_, t3) := Txn.read t2 (key .clock zone gid)
        let t4 := Txn.clear t3 (holdsKey zone gid)
        let t5 := Txn.set t4 (key .owner zone gid) (u32le SERVER)
        let t6 := Txn.set t5 (key .clock zone gid) (beBytes 6 h'.l ++ beBytes 2 h'.c)
        match Txn.commit t6 live with
        | (.ok, s') => .committed s'
        | _ => .conflict

-- ── controls: the authority-ricochet scenario, as the serializable store sees it ────────────────

private def mkCube (owner : UInt32) : EntityEtnf.Ent :=
  { cls := .node, owner := owner, posUm := (100, 100, 100), rot := (0, 0, 0), vel := (0, 0, 0),
    accel := (0, 0, 0), hlc := Hlc.pack ⟨1000, 0⟩, subIndex := 0,
    payload := List.replicate EntityPacket.PAYLOAD_LEN 0 }
/-- A neutral cube (gid 5), controlled by the server authority, not held. -/
private def s0 : Store := EntityEtnf.assert [] 1 5 (mkCube SERVER)

-- Grab a neutral cube: holds and controls both go to player 7.
#guard (match grabTxn s0 s0 1 5 7 1000 with
        | .committed s' => readHolds s' 1 5 == some 7
            && (match EntityEtnf.read s' 1 5 with | some e => e.owner == 7 | none => false)
        | _ => false)
-- Two concurrent grabs of one cube: the first commits, the second's read-set moved → conflict.
-- This is the headline — exactly one holder, no fork, by serializability.
#guard (match grabTxn s0 s0 1 5 7 1000 with
        | .committed s1 => (match grabTxn s0 s1 1 5 9 1000 with | .conflict => true | _ => false)
        | _ => false)
-- A grab is denied while another player holds the cube (ownership stronger than authority).
#guard (match grabTxn s0 s0 1 5 7 1000 with
        | .committed s1 => (match grabTxn s1 s1 1 5 9 1000 with | .denied => true | _ => false)
        | _ => false)
-- Authority of a neutral cube is takeable (throw into empty space).
#guard (match takeAuthorityTxn s0 s0 1 5 8 1000 with | .committed _ => true | _ => false)
-- Authority of a HELD cube cannot be stolen (held by 7, taker 9 → denied).
#guard (match grabTxn s0 s0 1 5 7 1000 with
        | .committed s1 => (match takeAuthorityTxn s1 s1 1 5 9 1000 with | .denied => true | _ => false)
        | _ => false)
-- A merely-controlled cube (no holds) stays takeable by another: 8 takes control, then 9 takes it.
#guard (match takeAuthorityTxn s0 s0 1 5 8 1000 with
        | .committed s1 => (match takeAuthorityTxn s1 s1 1 5 9 1000 with | .committed _ => true | _ => false)
        | _ => false)
-- Only the holder may release: a non-holder is denied; the holder clears `holds`.
#guard (match grabTxn s0 s0 1 5 7 1000 with
        | .committed s1 =>
          (match releaseTxn s1 s1 1 5 9 1000 with | .denied => true | _ => false)
          && (match releaseTxn s1 s1 1 5 7 1000 with
              | .committed s2 => readHolds s2 1 5 == none | _ => false)
        | _ => false)
-- Release hands `controls` back to the server with `holds`: the server simulates the thrown cube, so
-- the thrower keeps no authority over it, and its next state commit (a hand-pose push) is denied.
#guard (match grabTxn s0 s0 1 5 7 1000 with
        | .committed s1 =>
          (match releaseTxn s1 s1 1 5 7 1000 with
           | .committed s2 =>
             (match EntityEtnf.read s2 1 5 with | some e => e.owner == SERVER | none => false)
             && (match CommitTxn.commitTickTxn s2 s2 1 5 7 (200, 200, 200) (0, 0, 0) (0, 0, 0) (0, 0, 0) 1001 with
                 | .denied => true | _ => false)
           | _ => false)
        | _ => false)

end Hidama.Authority
