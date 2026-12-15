import Hidama.Storage
import Hidama.EntityPacket
import Hidama.EntityEtnf
import Hidama.EntityOps
import Hidama.Hlc
import Hidama.CommitTxn
/-!
# hidama — the fabric zone + cross-zone hand-over, ported to ETNF-on-FDB (spike 5014)

A port of fz's `FabricZone` (from entities-godot's `multiplayer_fabric`, via the vendored
`contrib/fz/src/zone`) into the new design. fz ran **one zone per process** and migrated an entity
between zones with a **three-phase intent/ACK protocol**:

    OWNED --handover--> STAGING --(ACK)--> gone        (sender; back to OWNED on RTT timeout)
                        INCOMING --(+1 tick)--> OWNED   (receiver)

with Jacobson/Karels RTT estimation to time the hand-over, a per-slot ring allocator, ghost rows for
cross-zone interest, and a **SQLite crash journal** whose image the host flushed and replayed. Three
of its test "plants" (`plant_double_handover`, `plant_intent_without_payload`, `plant_ack_before_commit`)
exist precisely because that protocol is *eventually* consistent across separate processes and can
briefly put one entity in two places.

**The consolidation.** In the new design every zone shares **one logical FoundationDB**, so a
hand-over is a **single strict-serializable commit** that atomically moves the entity's `(zone, gid)`
key. The source and target zones are different subspaces of the **same cluster**, generally on
different shards, but FDB's own commit path (commit proxy → resolvers → tlogs) makes that cross-shard
write atomic and strict-serializable in **one transaction** — **no two-phase or parallel-commit
protocol is needed**, and adding one would break the single-commit guarantee that yields zero forks.
A cross-*cluster* hand-over of a **live** entity would need a cross-domain atomic commit; running the
authoritative store across datacenters that way is the non-goal. Backup and failover to a replacement
or upgraded cluster still happen — a server upgrade is technically a cross-cluster transfer — but at a
**single consistent FDB version** (a snapshot restore, or a DR cutover during a drain), as a
whole-store move, *not* a per-entity cross-cluster transaction. FDB includes every committed
hand-over up to the cutover version atomically and none after, so no hand-over is torn and the
**zero-fork invariant survives the cutover**. There is no STAGING/INCOMING limbo, no ACK, no RTT
timeout, and **double-hand-over is impossible** — the same collapse the authority fork underwent
(`Authority.lean`). The SQLite crash
journal becomes **logic programming in FoundationDB** — hidama's relational-logic relations (ETNF),
committed and queried under strict serializability, *are* the log, replacing fz's serialize-the-DB-
image flush and replay; the Hilbert-curve field fz carried
(`GhostSnap.ghost_hilbert`) becomes the **proven Morton code** (`PositionalKey`, since the Hilbert
curve could not be formally proved); ghost interest becomes an AOI range read (`EntityOps.aoiBox`)
across the Morton keyspace; pose/entity state is the `EntityEtnf` relations. What stays executable
(the dirty tier) — the relay (fz ran 60 Hz; the new design runs 64 Hz), the RTT math, the wire
packing — is not authoritative state and is not modelled here.
-/

namespace Hidama.Zone

open Hidama.Storage (Store Txn txnBegin)
open Hidama.EntityEtnf (Rel key u32le beBytes Ent read assert)
open Hidama.EntityPacket (Class)
open Hidama.CommitTxn (Outcome)

/-- Is entity `gid` present in zone `zone`? -/
def inZone (s : Store) (zone gid : UInt32) : Bool := (read s zone gid).isSome

/-- Clock value (the two HLC components) for a packed wire clock. -/
private def clockOf (hlc : UInt64) : Val := let h := Hlc.unpack hlc; beBytes 6 h.l ++ beBytes 2 h.c

/-- Write the entity's relations + positional index into a transaction at `(zone, gid)`. -/
private def txnPut (t : Txn) (zone gid : UInt32) (e : Ent) : Txn :=
  let t := Txn.set t (key .entity zone gid) [e.cls.toByte]
  let t := Txn.set t (key .owner zone gid) (u32le e.owner)
  let t := Txn.set t (key .transform zone gid) (EntityEtnf.transformVal e)
  let t := Txn.set t (key .motion zone gid) (EntityEtnf.motionVal e)
  let t := Txn.set t (key .clock zone gid) (clockOf e.hlc)
  let t := if e.subIndex ≠ 0 then Txn.set t (key .subIndex zone gid) (u32le e.subIndex) else t
  let t := if e.payload.any (· != 0) then Txn.set t (key .payload zone gid) e.payload else t
  Txn.set t (EntityOps.posIndexKey zone (EntityOps.codeOfPos e.posUm) gid.toNat) (u32le gid)

/-- Clear the entity's relations + positional index from a transaction at `(zone, gid)`. -/
private def txnClear (t : Txn) (zone gid : UInt32) (code : Nat) : Txn :=
  let t := Txn.clear t (key .entity zone gid)
  let t := Txn.clear t (key .owner zone gid)
  let t := Txn.clear t (key .transform zone gid)
  let t := Txn.clear t (key .motion zone gid)
  let t := Txn.clear t (key .clock zone gid)
  let t := Txn.clear t (key .subIndex zone gid)
  let t := Txn.clear t (key .payload zone gid)
  Txn.clear t (EntityOps.posIndexKey zone code gid.toNat)

/-- **Hand-over** entity `gid` from `zone` to `toZone`, by `writer`, at physical time `pt` — fz's
    whole OWNED→STAGING→INCOMING→ACK protocol as one strict-serializable commit. Tracked-reads the
    source `Owner`/`Clock`/`Entity` (the REBAC authority + version read-set), then in one atomic
    write clears `(zone, gid)` and asserts the entity at `(toZone, gid)` with the clock advanced.
    `denied` if the entity is absent or `writer` is not its owner; `conflict` if a concurrent writer
    moved the read-set (so two hand-overs of one entity can never both land); `committed` otherwise.
    The entity is in exactly one zone at every committed point. -/
def handoverTxn (base live : Store) (zone gid toZone writer : UInt32) (pt : Nat) : Outcome :=
  match read base zone gid with
  | none => .denied
  | some old =>
    if old.owner != writer then .denied
    else match Hlc.send (Hlc.unpack old.hlc) pt with
      | none => .overflow
      | some h' =>
        let new : Ent := { old with hlc := h'.pack }
        let t0 := txnBegin base
        let (_, t1) := Txn.read t0 (key .owner zone gid)
        let (_, t2) := Txn.read t1 (key .clock zone gid)
        let (_, t3) := Txn.read t2 (key .entity zone gid)
        let t4 := txnClear t3 zone gid (EntityOps.codeOfPos old.posUm)
        let t5 := txnPut t4 toZone gid new
        match Txn.commit t5 live with
        | (.ok, s') => .committed s'
        | (.conflict, _) => .conflict
        | (.commitUnknown, _) => .conflict

/-- Spawn an entity this zone owns (fz `Zone::spawn`). -/
def spawn (s : Store) (zone gid : UInt32) (e : Ent) : Store := EntityOps.assertEntity s zone gid e

-- ── controls: the hand-over is atomic, single-zone, and fork-free ───────────────────────────────

private def mkEnt (owner : UInt32) (p : Int64 × Int64 × Int64) : Ent :=
  { cls := .avatar, owner := owner, posUm := p, rot := (0,0,0), vel := (0,0,0), accel := (0,0,0),
    hlc := Hlc.pack ⟨1000, 0⟩, subIndex := 0, payload := List.replicate EntityPacket.PAYLOAD_LEN 0 }
/-- Entity gid 5 owned by player 7, spawned in zone 1. -/
private def s0 : Store := spawn [] 1 5 (mkEnt 7 (100, 100, 100))

-- A hand-over moves the entity: gone from zone 1, present in zone 2, owner preserved, clock advanced.
#guard (match handoverTxn s0 s0 1 5 2 7 1000 with
        | .committed s' => (!inZone s' 1 5) && inZone s' 2 5
            && (match read s' 2 5 with | some e => e.owner == 7 && e.hlc == Hlc.pack ⟨1000,1⟩ | none => false)
        | _ => false)
-- The entity is never in two zones at once after a committed hand-over.
#guard (match handoverTxn s0 s0 1 5 2 7 1000 with
        | .committed s' => !(inZone s' 1 5 && inZone s' 2 5)
        | _ => false)
-- Two concurrent hand-overs of the same entity (to zone 2 and zone 3): the first commits, the
-- second's tracked read-set moved → conflict. No double-hand-over, no split. (fz needed STAGING/ACK
-- + a double-handover plant to guard this; here serializability does.)
#guard (match handoverTxn s0 s0 1 5 2 7 1000 with
        | .committed s1 => (match handoverTxn s0 s1 1 5 3 7 1000 with | .conflict => true | _ => false)
        | _ => false)
-- A non-owner cannot hand the entity over (REBAC).
#guard (match handoverTxn s0 s0 1 5 2 99 1000 with | .denied => true | _ => false)
-- Handing over an absent entity is denied.
#guard (match handoverTxn s0 s0 1 404 2 7 1000 with | .denied => true | _ => false)

end Hidama.Zone
