import Hidama.Storage
import Hidama.EntityPacket
import Hidama.EntityEtnf
import Hidama.PositionalKey
import Hidama.Hlc
/-!
# hidama — the two M2 operations: AOI range-query and the owner-checked tick-commit (spike 5013)

Built on the ETNF schema (`EntityEtnf`) and the Morton key (`PositionalKey`):

* **Positional index** — assert writes, besides the seven relations, an index row keyed
  `(zone, morton-code, gid)` so entities sort by position and an area-of-interest is a **range
  read**. The index is maintained *in the same write* as the entity (no second-source drift).
* **AOI query** — a range read over a prefix cell's code interval, then an exact in-box filter and
  a join to `Entity` (`class`): the relational-logic read the engine answers.
* **Tick-commit** (single row) — guarded by the `Owner` REBAC tuple (only the owner may commit),
  advances `Clock` by the HLC send rule (`Hlc.send`), rewrites `Transform`/`Motion`, and moves the
  positional index entry. One durable commit = one row, no batching.

A model over `Store` (= `MemStorage`); the Flow-actor path (5011) runs the same shape over FDB.
-/

namespace Hidama.EntityOps

open Hidama.Storage (Store)
open Hidama.EntityPacket (Class)

/-- Model zone frame: positions in `[0, ZEXT)` µm map to the 10-bit normalized range. A real zone
    supplies its own bounds; `ZEXT = 1024` makes µm map 1:1 to normalized units for the controls. -/
def ZMIN : Int := 0
def ZEXT : Int := 1024

/-- The index subspace tag (distinct from the seven `EntityEtnf.Rel` tags 1–7). -/
def posIdxTag : UInt8 := 8

def normCoords (p : Int64 × Int64 × Int64) : Nat × Nat × Nat :=
  (PositionalKey.normalizeCoord p.1.toInt ZMIN ZEXT,
   PositionalKey.normalizeCoord p.2.1.toInt ZMIN ZEXT,
   PositionalKey.normalizeCoord p.2.2.toInt ZMIN ZEXT)

/-- The Morton code of a position in the model zone frame. -/
def codeOfPos (p : Int64 × Int64 × Int64) : Nat :=
  let (nx, ny, nz) := normCoords p
  PositionalKey.morton3D nx ny nz

/-- Index row key `(posIdxTag, zone, code, gid)`: code before gid, so a code interval is contiguous. -/
def posIndexKey (zone : UInt32) (code gid : Nat) : Key :=
  TupleCodec.encode [[posIdxTag], EntityEtnf.beBytes 4 zone.toNat,
                     EntityEtnf.beBytes 4 code, EntityEtnf.beBytes 4 gid]

/-- Assert the entity into the seven relations *and* its positional index row. -/
def assertEntity (s : Store) (zone gid : UInt32) (e : EntityEtnf.Ent) : Store :=
  let s := EntityEtnf.assert s zone gid e
  Store.set s (posIndexKey zone (codeOfPos e.posUm) gid.toNat) (EntityEtnf.u32le gid)

/-- AOI query: the `(gid, class, pos)` of every entity whose Morton code is in `[codeLo, codeHi)`
    and whose position lies in the box `[x0,x1]×[y0,y1]×[z0,z1]` (normalized). One range read over
    the positional index, an exact in-box filter, and a join to `Entity`. -/
def aoiBox (s : Store) (zone : UInt32) (codeLo codeHi : Nat)
    (x0 x1 y0 y1 z0 z1 : Nat) : List (UInt32 × Class × (Int64 × Int64 × Int64)) :=
  let lo := posIndexKey zone codeLo 0
  let hi := posIndexKey zone codeHi 0
  let rows := (Hidama.Storage.txnBegin s).getRange lo hi
  rows.filterMap fun kv =>
    let gid := EntityPacket.getU32 kv.2.toArray 0
    match EntityEtnf.read s zone gid with
    | some e =>
      let (nx, ny, nz) := normCoords e.posUm
      if x0 ≤ nx ∧ nx ≤ x1 ∧ y0 ≤ ny ∧ ny ≤ y1 ∧ z0 ≤ nz ∧ nz ≤ z1 then
        some (gid, e.cls, e.posUm)
      else none
    | none => none

/-- Authoritative single-row tick-commit for `(zone, gid)` by `writer` at physical time `pt`.
    `none` when the entity is absent, when `writer` is not its `Owner` (REBAC), or when the HLC
    counter would overflow. Otherwise: advance `Clock`, rewrite `Transform`/`Motion`, and move the
    positional index to the new code. -/
def commitTick (s : Store) (zone gid writer : UInt32)
    (newPos : Int64 × Int64 × Int64) (newRot newVel newAccel : Int16 × Int16 × Int16)
    (pt : Nat) : Option Store :=
  match EntityEtnf.read s zone gid with
  | none => none
  | some old =>
    if old.owner != writer then none
    else match Hlc.send (Hlc.unpack old.hlc) pt with
      | none => none
      | some h' =>
        let new : EntityEtnf.Ent :=
          { old with posUm := newPos, rot := newRot, vel := newVel, accel := newAccel, hlc := h'.pack }
        let s1 := Store.clear s (posIndexKey zone (codeOfPos old.posUm) gid.toNat)
        some (assertEntity s1 zone gid new)

-- ── controls ──────────────────────────────────────────────────────────────────────────────────

private def mkEnt (owner : UInt32) (p : Int64 × Int64 × Int64) : EntityEtnf.Ent :=
  { cls := .avatar, owner := owner, posUm := p, rot := (0,0,0), vel := (0,0,0), accel := (0,0,0),
    hlc := Hlc.pack ⟨1000, 0⟩, subIndex := 0, payload := List.replicate EntityPacket.PAYLOAD_LEN 0 }

/-- A store with two owned entities: gid 5 at (100,100,100) and gid 9 at (900,100,100). -/
private def s0 : Store :=
  assertEntity (assertEntity [] 1 5 (mkEnt 7 (100,100,100))) 1 9 (mkEnt 7 (900,100,100))

-- AOI over the whole code space but the box [0,500]³ returns only the in-box entity (gid 5).
#guard (aoiBox s0 1 0 1073741824 0 500 0 500 0 500).map (·.1) == [5]
-- A box that excludes both returns nothing.
#guard (aoiBox s0 1 0 1073741824 600 800 0 500 0 500).map (·.1) == []
-- The owner's tick-commit succeeds and advances the clock (l unchanged → counter +1), moving pos.
#guard (match commitTick s0 1 5 7 (200,100,100) (0,0,0) (0,0,0) (0,0,0) 1000 with
        | some s' => match EntityEtnf.read s' 1 5 with
          | some e => e.posUm == ((200,100,100) : Int64 × Int64 × Int64) && e.hlc == Hlc.pack ⟨1000, 1⟩
          | none => false
        | none => false)
-- A non-owner's commit is refused (REBAC).
#guard (commitTick s0 1 5 99 (200,100,100) (0,0,0) (0,0,0) (0,0,0) 1000).isNone
-- After the owner moves gid 5 to (900,…), the AOI box [0,500]³ no longer sees it.
#guard (match commitTick s0 1 5 7 (900,100,100) (0,0,0) (0,0,0) (0,0,0) 1000 with
        | some s' => (aoiBox s' 1 0 1073741824 0 500 0 500 0 500).map (·.1) == []
        | none => false)

end Hidama.EntityOps
