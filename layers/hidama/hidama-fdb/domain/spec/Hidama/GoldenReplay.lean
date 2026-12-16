import Hidama.EntityPacket
import Hidama.EntityEtnf
import Hidama.Storage
/-!
# hidama — golden-trace replay for the entity packet + ETNF store (spike 5013)

Replays the vendored `packet_golden_full.csv` (the upstream contract's 64-row golden) through
hidama's decoder and ETNF store, as a runnable gate (`lake exe etnf-golden <csv>`):

1. **Codec** (mirrors upstream `GoldenCheck.rowError`): each row's `hex` decodes to the listed
   decimal fields and re-encodes back to the same `hex`.
2. **ETNF store round-trip**: the decoded packet is asserted into the seven relations and read
   back identically — the store preserves the packet contract.
3. **Negative control**: every single-bit flip of row 0's hex is caught by the codec check (a
   harness that cannot tell a bad row from a good one fails here).
-/

namespace Hidama.GoldenReplay

open Hidama.EntityPacket

def HEADER : String :=
  "hex,gid,pumx,pumy,pumz,velx,vely,velz,accx,accy,accz,hlc,class_owner,sub_index,swing_x,swing_z,twist,payload"
def NAMES : Array String := (HEADER.splitOn ",").toArray

def nibble (c : Char) : Option Nat :=
  let n := c.toNat
  if 48 ≤ n && n ≤ 57 then some (n - 48)
  else if 97 ≤ n && n ≤ 102 then some (n - 87) else none

def unhex (s : String) : Option (Array UInt8) := Id.run do
  let cs := s.toList.toArray
  if cs.size % 2 != 0 then return none
  let mut out : Array UInt8 := #[]
  for i in [0:cs.size / 2] do
    match nibble cs[2*i]!, nibble cs[2*i+1]! with
    | some a, some b => out := out.push (UInt8.ofNat (a*16 + b))
    | _, _ => return none
  return some out

/-- The 16 numeric fields in CSV column order. -/
def fieldsOf (d : Packet) : Array Int :=
  #[Int.ofNat d.gid.toNat, d.posUm.1.toInt, d.posUm.2.1.toInt, d.posUm.2.2.toInt,
    d.vel.1.toInt, d.vel.2.1.toInt, d.vel.2.2.toInt,
    d.accel.1.toInt, d.accel.2.1.toInt, d.accel.2.2.toInt,
    Int.ofNat d.hlc.toNat, Int.ofNat d.classOwner.toNat, Int.ofNat d.subIndex.toNat,
    d.rot.1.toInt, d.rot.2.1.toInt, d.rot.2.2.toInt]

/-- `none` when the row decodes to its listed fields and re-encodes to its `hex`. -/
def rowError (line : String) : Option String := Id.run do
  let c := (line.splitOn ",").toArray
  if c.size != NAMES.size then return some s!"{c.size} columns, expected {NAMES.size}"
  let some b := unhex c[0]! | return some "hex is not lowercase hexadecimal"
  if b.size != SIZE then return some s!"hex holds {b.size} bytes, expected {SIZE}"
  let d := decode b
  let want := fieldsOf d
  for i in [0:want.size] do
    if c[i+1]! != toString want[i]! then
      return some s!"{NAMES[i+1]!} listed as {c[i+1]!}, hex decodes to {want[i]!}"
  if c[17]! != hex d.payload then return some s!"payload listed as {c[17]!}, decodes to {hex d.payload}"
  if hex (encode d) != c[0]! then return some s!"re-encodes to {hex (encode d)}"
  return none

def flipBit (line : String) (bit : Nat) : String :=
  match line.splitOn "," with
  | h :: rest =>
    match unhex h with
    | some b => ",".intercalate (hex (b.set! (bit/8) (b[bit/8]! ^^^ UInt8.ofNat (1 <<< (bit%8)))) :: rest)
    | none => line
  | [] => line

/-- Project a decoded packet onto the ETNF entity (drops a packet whose class byte is unlisted). -/
def toEnt (p : Packet) : Option EntityEtnf.Ent :=
  (splitClassOwner p.classOwner).map fun (cls, owner) =>
    { cls := cls, owner := owner, posUm := p.posUm, rot := p.rot, vel := p.vel,
      accel := p.accel, hlc := p.hlc, subIndex := p.subIndex, payload := p.payload.toList }

/-- `none` when the decoded packet asserts into the relations and reads back identically. -/
def etnfError (line : String) : Option String := Id.run do
  let c := (line.splitOn ",").toArray
  let some b := unhex (c[0]!) | return some "hex"
  if b.size != SIZE then return some "size"
  let p := decode b
  let some e := toEnt p | return some "unlisted class"
  let s := EntityEtnf.assert [] 1 p.gid e
  match EntityEtnf.read s 1 p.gid with
  | none => return some "entity row absent after assert"
  | some e' => if e' == e then return none else return some "ETNF round-trip mismatch"

def run (args : List String) : IO UInt32 := do
  let path := args.headD "spike/5013-entity-etnf/fixtures/packet_golden_full.csv"
  let text ← IO.FS.readFile path
  let lines := ((text.splitOn "\n").filter (· != "")).toArray
  if lines.size == 0 || lines[0]! != HEADER then
    IO.println s!"etnf-golden FAIL {path}: header row is not {HEADER}"; return 1
  let rows := lines.extract 1 lines.size
  let mut fails := 0
  if rows.size != 64 then
    IO.println s!"etnf-golden FAIL {path}: {rows.size} rows, expected 64"; fails := fails + 1
  for i in [0:rows.size] do
    if let some e := rowError rows[i]! then
      IO.println s!"etnf-golden FAIL codec row {i}: {e}"; fails := fails + 1
    if let some e := etnfError rows[i]! then
      IO.println s!"etnf-golden FAIL store row {i}: {e}"; fails := fails + 1
  -- negative control: every single-bit flip of row 0's hex must be caught
  let mut missed := 0
  if rows.size > 0 then
    for bit in [0:SIZE*8] do
      if (rowError (flipBit rows[0]! bit)).isNone then missed := missed + 1
  if missed > 0 then
    IO.println s!"etnf-golden FAIL: {missed} of {SIZE*8} single-bit flips of row 0 not caught"
    fails := fails + 1
  if fails > 0 then return 1
  IO.println s!"etnf-golden PASS: {rows.size} rows decode, re-encode, and round-trip the ETNF store; all {SIZE*8} single-bit flips of row 0 caught"
  return 0

end Hidama.GoldenReplay

def main (args : List String) : IO UInt32 := Hidama.GoldenReplay.run args
