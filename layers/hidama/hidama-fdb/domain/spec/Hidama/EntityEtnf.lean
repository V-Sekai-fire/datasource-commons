import Hidama.Types
import Hidama.Storage
import Hidama.Tuple
import Hidama.EntityPacket
import Hidama.Hlc
/-!
# hidama — the entity-server's authoritative state in ETNF (spike 5013, M2)

One fact per relation, keyed `(zone, gid)`, no NULLs. The 100-byte packet
(`Hidama.EntityPacket`) is projected onto seven relations:

* `Entity (zone,gid) → class` — existence + kind
* `Transform (zone,gid) → pumx,pumy,pumz, swing_x,swing_z,twist` — authoritative pose
* `Motion (zone,gid) → velx,vely,velz, accx,accy,accz` — for the relay's dead-reckoning
* `Owner (zone,gid) → owner` — the REBAC authority tuple
* `Clock (zone,gid) → hlcMs, hlcCounter` — the HLC's two components (physical ms + counter),
  which the commit advances by distinct rules (stored as two attributes, not one packed int)
* `SubIndex (zone,gid) → sub_index` — **satellite**: a row exists iff non-zero
* `Payload (zone,gid) → bytes` — **satellite**: a row exists iff it carries content

Each relation is its own one-byte key subspace on `TupleCodec`; `(zone, gid)` are
order-preserving big-endian so a zone's rows are contiguous and sort by id. Field
values reuse the verified little-endian packet codec, so the store round-trips the
packet contract byte-for-byte. A satellite's absence *is* the zero/empty value —
ETNF decomposition with no NULLs.
-/

namespace Hidama.EntityEtnf

open Hidama.Storage (Store)
open Hidama.EntityPacket (Packet Class splitClassOwner)

/-- Big-endian fixed-width unsigned bytes — order-preserving under byte-lex, so keys sort by value. -/
def beBytes (width n : Nat) : List UInt8 :=
  (List.range width).reverse.map (fun i => UInt8.ofNat ((n >>> (i * 8)) % 256))

/-- Big-endian bytes → Nat (the inverse of `beBytes` for values within the width). -/
def beToNat (bs : List UInt8) : Nat := bs.foldl (fun acc b => acc * 256 + b.toNat) 0

/-- The seven ETNF relations, each a distinct one-byte key subspace. -/
inductive Rel | entity | transform | motion | owner | clock | subIndex | payload
  deriving DecidableEq, Repr

def Rel.tag : Rel → UInt8
  | .entity => 1 | .transform => 2 | .motion => 3 | .owner => 4
  | .clock => 5 | .subIndex => 6 | .payload => 7

/-- Row key `(rel, zone, gid)`: the relation subspace, then zone, then gid — all order-preserving. -/
def key (r : Rel) (zone gid : UInt32) : Key :=
  TupleCodec.encode [[r.tag], beBytes 4 zone.toNat, beBytes 4 gid.toNat]

-- fixed-width little-endian field bytes, through the verified packet codec
def i64le (v : Int64)  : List UInt8 := (EntityPacket.putI64 (Array.replicate 8 0) 0 v).toList
def i16le (v : Int16)  : List UInt8 := (EntityPacket.putI16 (Array.replicate 2 0) 0 v).toList
def u32le (v : UInt32) : List UInt8 := (EntityPacket.putU32 (Array.replicate 4 0) 0 v).toList
def u64le (v : UInt64) : List UInt8 := (EntityPacket.putU64 (Array.replicate 8 0) 0 v).toList

/-- The authoritative per-entity state the relations hold. -/
structure Ent where
  cls      : Class
  owner    : UInt32
  posUm    : Int64 × Int64 × Int64
  rot      : Int16 × Int16 × Int16
  vel      : Int16 × Int16 × Int16
  accel    : Int16 × Int16 × Int16
  hlc      : UInt64
  subIndex : UInt32
  payload  : List UInt8
  deriving Repr, DecidableEq, BEq

def transformVal (e : Ent) : Val :=
  i64le e.posUm.1 ++ i64le e.posUm.2.1 ++ i64le e.posUm.2.2 ++
  i16le e.rot.1 ++ i16le e.rot.2.1 ++ i16le e.rot.2.2
def motionVal (e : Ent) : Val :=
  i16le e.vel.1 ++ i16le e.vel.2.1 ++ i16le e.vel.2.2 ++
  i16le e.accel.1 ++ i16le e.accel.2.1 ++ i16le e.accel.2.2

/-- Assert the authoritative facts for `(zone, gid)`. The `subIndex`/`payload` satellites are
    written only when they carry content — an absent satellite row *is* the zero/empty value. -/
def assert (s : Store) (zone gid : UInt32) (e : Ent) : Store := Id.run do
  let mut s := s
  s := Store.set s (key .entity zone gid) [e.cls.toByte]
  s := Store.set s (key .owner zone gid) (u32le e.owner)
  s := Store.set s (key .transform zone gid) (transformVal e)
  s := Store.set s (key .motion zone gid) (motionVal e)
  s := Store.set s (key .clock zone gid)
         (let h := Hlc.unpack e.hlc; beBytes 6 h.l ++ beBytes 2 h.c)
  if e.subIndex ≠ 0 then s := Store.set s (key .subIndex zone gid) (u32le e.subIndex)
  if e.payload.any (· != 0) then s := Store.set s (key .payload zone gid) e.payload
  return s

/-- Read the entity back. `none` when the `Entity` row is absent (the entity does not exist). -/
def read (s : Store) (zone gid : UInt32) : Option Ent := do
  let eb ← Store.get s (key .entity zone gid)
  let cls ← Class.ofByte? (eb.headD 0)
  let ob ← Store.get s (key .owner zone gid)
  let tb ← Store.get s (key .transform zone gid)
  let mb ← Store.get s (key .motion zone gid)
  let cb ← Store.get s (key .clock zone gid)
  let ta := tb.toArray; let ma := mb.toArray
  let si := match Store.get s (key .subIndex zone gid) with
            | some v => EntityPacket.getU32 v.toArray 0
            | none => 0
  let pl := (Store.get s (key .payload zone gid)).getD (List.replicate EntityPacket.PAYLOAD_LEN 0)
  some
    { cls := cls
      owner := EntityPacket.getU32 ob.toArray 0
      posUm := (EntityPacket.getI64 ta 0, EntityPacket.getI64 ta 8, EntityPacket.getI64 ta 16)
      rot := (EntityPacket.getI16 ta 24, EntityPacket.getI16 ta 26, EntityPacket.getI16 ta 28)
      vel := (EntityPacket.getI16 ma 0, EntityPacket.getI16 ma 2, EntityPacket.getI16 ma 4)
      accel := (EntityPacket.getI16 ma 6, EntityPacket.getI16 ma 8, EntityPacket.getI16 ma 10)
      hlc := Hlc.pack ⟨beToNat (cb.take 6), beToNat (cb.drop 6)⟩
      subIndex := si
      payload := pl }

-- ── round-trip controls: assert then read recovers the entity (no NULLs, satellites included) ──

/-- A movement entity with a non-zero sub-index and a payload that carries content. -/
private def eMove : Ent :=
  { cls := .avatar, owner := 0x000777, posUm := (1000000, -2000000, 3000000),
    rot := (100, -200, 300), vel := (1, -2, 3), accel := (4, -5, 6),
    hlc := 1780000000000 * 65536 + 42, subIndex := 9,
    payload := (List.range EntityPacket.PAYLOAD_LEN).map (fun i => UInt8.ofNat ((i * 31 + 1) % 256)) }

/-- A node entity with both satellites empty (sub-index 0, all-zero payload). -/
private def eBare : Ent :=
  { cls := .node, owner := 1, posUm := (0, 0, 0), rot := (0, 0, 0), vel := (0, 0, 0),
    accel := (0, 0, 0), hlc := 0, subIndex := 0,
    payload := List.replicate EntityPacket.PAYLOAD_LEN 0 }

-- The full entity, satellites present, round-trips through the relations.
#guard read (assert [] 1 99 eMove) 1 99 == some eMove
-- With both satellites absent, the entity still round-trips (absence = zero/empty).
#guard read (assert [] 2 7 eBare) 2 7 == some eBare
-- A different (zone, gid) does not exist in a store that holds only eMove.
#guard read (assert [] 1 99 eMove) 1 100 == none
#guard read (assert [] 1 99 eMove) 2 99 == none

end Hidama.EntityEtnf
