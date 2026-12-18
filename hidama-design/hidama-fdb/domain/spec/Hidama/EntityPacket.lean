/-!
# hidama — the 100-byte fabric entity packet (integral codec)

The authoritative decoder for the fixed 100-byte, all-integral entity packet
(`V-Sekai-fire/contract-entity-packet`, RFD 2442/2443). This is a faithful
reimplementation of the upstream `EntityPacket/Codec.lean` integral core — the
same Lean toolchain (v4.34.1), so offsets, scales and the little-endian get/put
helpers port 1:1. The upstream file additionally carries the swing-twist ↔
quaternion rendering math (Float); the authoritative store keeps `rot` verbatim
as three Int16 wire codes, so that part is deliberately omitted here.

`class_owner = (class << 24) | owner`; a class byte that is not listed is not a
class and its packet is dropped. The `command` class (128) reuses the pos/vel/
accel/rot bytes as a 78-byte data run; `sub_index` then splits into
`(used << 16) | type`.

## Canonical spatial frame

Every spatial field is in ONE canonical frame: **Y-up, right-handed, -Z forward,
metres** (the Godot convention). `pos` is absolute micrometres in this frame, so
height is `pos.y`; `vel` and `accel` share these axes; `rot` is the orientation
in this frame. This is the single source of truth — the authority and the store
never convert (zero conversion on the deterministic path); the sim guest emits
Godot-native, so a Godot renderer is native. A renderer in a left-handed
convention (e.g. Babylon, +Z forward) converts only at its own mesh boundary with
a handedness flip (negate Z): position `(x,y,z) → (x,y,-z)` and quaternion
`(x,y,z,w) → (-x,-y,z,w)`; both are involutions (same map each direction).
-/

namespace Hidama.EntityPacket

/-- The whole packet is 100 bytes; nothing on the wire is a float. -/
def SIZE : Nat := 100
def PAYLOAD_OFFSET : Nat := 62
/-- Two tail bytes kept for a field not yet needed; senders zero them, receivers ignore them. -/
def RESERVED_LEN : Nat := 2
/-- 36 opaque payload bytes. -/
def PAYLOAD_LEN : Nat := SIZE - PAYLOAD_OFFSET - RESERVED_LEN

-- Field offsets — typed once (the upstream spec, the C header and this reader must agree).
def OFF_GID : Nat := 0
def OFF_POS : Nat := 4          -- three Int64, 8 apart (absolute micrometres)
def OFF_VEL : Nat := 28         -- three Int16, 2 apart
def OFF_ACCEL : Nat := 34       -- three Int16, 2 apart
def OFF_HLC : Nat := 40         -- one UInt64: high 48 bits ms, low 16 bits counter
def OFF_CLASS_OWNER : Nat := 48
def OFF_SUB_INDEX : Nat := 52
def OFF_ROT : Nat := 56         -- three Int16, 2 apart (swing-twist wire codes)
def OFF_RESERVED : Nat := SIZE - RESERVED_LEN

/-- Velocity i16 scale, micrometres per tick (full scale). -/
def V_MAX_UM_PER_TICK : Nat := 500000
/-- Acceleration i16 scale, micrometres per tick squared: twice the velocity full scale. -/
def A_MAX_UM_PER_TICK2 : Nat := 2 * V_MAX_UM_PER_TICK

#guard SIZE == 100
#guard PAYLOAD_LEN == 36
#guard OFF_RESERVED == 98
#guard A_MAX_UM_PER_TICK2 == 1000000

abbrev Bytes := Array UInt8

-- ── little-endian get/put, for the widths the packet uses ──────────────────────

def putU32 (b : Bytes) (off : Nat) (v : UInt32) : Bytes := Id.run do
  let mut b := b
  for i in [0:4] do
    b := b.set! (off + i) (((v >>> (UInt32.ofNat (i*8))) &&& 0xFF).toUInt8)
  return b
def getU32 (b : Bytes) (off : Nat) : UInt32 := Id.run do
  let mut v : UInt32 := 0
  for i in [0:4] do
    v := v ||| ((b[off+i]!).toUInt32 <<< (UInt32.ofNat (i*8)))
  return v

def putU64 (b : Bytes) (off : Nat) (v : UInt64) : Bytes := Id.run do
  let mut b := b
  for i in [0:8] do
    b := b.set! (off + i) (((v >>> (UInt64.ofNat (i*8))) &&& 0xFF).toUInt8)
  return b
def getU64 (b : Bytes) (off : Nat) : UInt64 := Id.run do
  let mut v : UInt64 := 0
  for i in [0:8] do
    v := v ||| ((b[off+i]!).toUInt64 <<< (UInt64.ofNat (i*8)))
  return v

def putI64 (b : Bytes) (off : Nat) (v : Int64) : Bytes := Id.run do
  let u : UInt64 := v.toUInt64
  let mut b := b
  for i in [0:8] do
    b := b.set! (off + i) (((u >>> (UInt64.ofNat (i*8))) &&& 0xFF).toUInt8)
  return b
def getI64 (b : Bytes) (off : Nat) : Int64 := Id.run do
  let mut u : UInt64 := 0
  for i in [0:8] do
    u := u ||| ((b[off+i]!).toUInt64 <<< (UInt64.ofNat (i*8)))
  return u.toInt64

def putI16 (b : Bytes) (off : Nat) (v : Int16) : Bytes :=
  let u : UInt16 := v.toUInt16
  let b := b.set! off ((u &&& 0xFF).toUInt8)
  b.set! (off+1) (((u >>> 8) &&& 0xFF).toUInt8)
def getI16 (b : Bytes) (off : Nat) : Int16 :=
  (((b[off]!).toUInt16) ||| ((b[off+1]!).toUInt16 <<< 8)).toInt16

-- ── the envelope ───────────────────────────────────────────────────────────────

/-- An entity envelope's integral fields (position already in μm; `rot` verbatim). -/
structure Packet where
  gid        : UInt32
  posUm      : Int64 × Int64 × Int64
  vel        : Int16 × Int16 × Int16
  accel      : Int16 × Int16 × Int16
  hlc        : UInt64
  classOwner : UInt32
  subIndex   : UInt32
  rot        : Int16 × Int16 × Int16
  payload    : Bytes
  deriving Repr

def encode (p : Packet) : Bytes := Id.run do
  let mut b : Bytes := Array.replicate SIZE 0
  b := putU32 b OFF_GID p.gid
  b := putI64 b OFF_POS p.posUm.1
  b := putI64 b (OFF_POS + 8) p.posUm.2.1
  b := putI64 b (OFF_POS + 16) p.posUm.2.2
  b := putI16 b OFF_VEL p.vel.1
  b := putI16 b (OFF_VEL + 2) p.vel.2.1
  b := putI16 b (OFF_VEL + 4) p.vel.2.2
  b := putI16 b OFF_ACCEL p.accel.1
  b := putI16 b (OFF_ACCEL + 2) p.accel.2.1
  b := putI16 b (OFF_ACCEL + 4) p.accel.2.2
  b := putU64 b OFF_HLC p.hlc
  b := putU32 b OFF_CLASS_OWNER p.classOwner
  b := putU32 b OFF_SUB_INDEX p.subIndex
  b := putI16 b OFF_ROT p.rot.1
  b := putI16 b (OFF_ROT + 2) p.rot.2.1
  b := putI16 b (OFF_ROT + 4) p.rot.2.2
  for i in [0:PAYLOAD_LEN] do
    if _ : i < p.payload.size then
      b := b.set! (PAYLOAD_OFFSET + i) (p.payload[i]!)
  return b

def decode (b : Bytes) : Packet :=
  { gid := getU32 b OFF_GID
    posUm := (getI64 b OFF_POS, getI64 b (OFF_POS + 8), getI64 b (OFF_POS + 16))
    vel := (getI16 b OFF_VEL, getI16 b (OFF_VEL + 2), getI16 b (OFF_VEL + 4))
    accel := (getI16 b OFF_ACCEL, getI16 b (OFF_ACCEL + 2), getI16 b (OFF_ACCEL + 4))
    hlc := getU64 b OFF_HLC
    classOwner := getU32 b OFF_CLASS_OWNER
    subIndex := getU32 b OFF_SUB_INDEX
    rot := (getI16 b OFF_ROT, getI16 b (OFF_ROT + 2), getI16 b (OFF_ROT + 4))
    payload := (Array.range PAYLOAD_LEN).map (fun i => b[PAYLOAD_OFFSET + i]!) }

-- ── class / owner ────────────────────────────────────────────────────────────────

/-- The top byte of `classOwner`. A number not listed is not a class → drop the packet. -/
inductive Class
  | unset | avatar | trackedPart | persona | prop | camera | light | node | command
  deriving DecidableEq, Repr

def Class.toByte : Class → UInt8
  | .unset => 0 | .avatar => 1 | .trackedPart => 2 | .persona => 3 | .prop => 4
  | .camera => 5 | .light => 6 | .node => 7 | .command => 128

def Class.ofByte? : UInt8 → Option Class
  | 0 => some .unset | 1 => some .avatar | 2 => some .trackedPart | 3 => some .persona
  | 4 => some .prop | 5 => some .camera | 6 => some .light | 7 => some .node
  | 128 => some .command | _ => none

/-- `(class, owner)` from the field, or `none` if the class byte is unlisted. Owner is 24 bits. -/
def splitClassOwner (w : UInt32) : Option (Class × UInt32) :=
  (Class.ofByte? (w >>> 24).toUInt8).map fun c => (c, w &&& 0xFFFFFF)

-- ── the `command` class reads pos/vel/accel/rot as a 78-byte data run ─────────────

def COMMAND_DATA_A_OFF : Nat := 4
def COMMAND_DATA_A_LEN : Nat := 36
def COMMAND_DATA_B_OFF : Nat := 56
def COMMAND_DATA_B_LEN : Nat := 42
def COMMAND_DATA_LEN : Nat := COMMAND_DATA_A_LEN + COMMAND_DATA_B_LEN

/-- `sub_index` of a command: low 16 bits = type, high 16 bits = used bytes of the run. -/
def splitCommandSubIndex (w : UInt32) : Option (UInt32 × UInt32) :=
  if (w >>> 16) <= COMMAND_DATA_LEN.toUInt32 then some (w &&& 0xFFFF, w >>> 16) else none

#guard COMMAND_DATA_LEN == 78
#guard COMMAND_DATA_A_OFF + COMMAND_DATA_A_LEN == 40
#guard COMMAND_DATA_B_OFF + COMMAND_DATA_B_LEN == 98
#guard splitClassOwner 0x80000009 == some (.command, 9)
#guard splitClassOwner 0x09000001 == none
#guard splitCommandSubIndex 0x004E0065 == some (101, 78)
#guard splitCommandSubIndex 0x004F0065 == none

-- ── hex, for the golden replay ────────────────────────────────────────────────────

/-- Lowercase hex of a byte array. -/
def hex (b : Bytes) : String :=
  b.foldl (fun s x =>
    s ++ String.ofList (Nat.toDigits 16 (x.toNat / 16))
      ++ String.ofList (Nat.toDigits 16 (x.toNat % 16))) ""

/-! ## Canonical world frame — GODOT (Y-up, right-handed, -Z forward, metres)

The wire / FDB / STATE feed is Godot-native. The netphys cube sim runs MuJoCo
(Z-up, right-handed) internally and converts at the guest I/O boundary
(`fdbserver/netphys/.../mjc_world_guest.c`). The change of basis MuJoCo → Godot
is the proper rotation `Rx(-90°)` that maps `+Z → +Y`:

```
        ⎡ 1  0  0 ⎤
  M  =  ⎢ 0  0  1 ⎥      det M = +1   (a rotation, never a reflection — both frames are RH)
        ⎣ 0 -1  0 ⎦
```

Positions and world vectors (velocities): `p_godot = M · p_mjc`. Orientations:
the matching quaternion similarity `q_godot = qM ⊗ q_mjc ⊗ qM⁻¹`, with
`qM = {w,x,y,z} = (√½, -√½, 0, 0)`. The inverse (Godot → MuJoCo, used for the
incoming grab/throw input ops) is `Mᵀ` (M is orthonormal). The transform is a
fixed deterministic linear map — no RNG — so it is BUGGIFY-safe and the
double-run physics digest stays bit-identical. A Godot client needs zero
conversion; a Babylon client needs only a handedness flip. -/

/-- Change of basis from the MuJoCo world frame (Z-up, RH) to the canonical Godot world frame
(Y-up, RH). Integer entries (a signed permutation) so the round-trip is exact. -/
def frameMjcToGodot : List (List Int) := [[1, 0, 0], [0, 0, 1], [0, -1, 0]]

/-- Entry `(i,j)` of a 3×3 integer matrix (0 outside range — the matrices here are always 3×3). -/
def mElem (m : List (List Int)) (i j : Nat) : Int := (m.getD i []).getD j 0
/-- 3×3 integer matrix product. -/
def mMul (a b : List (List Int)) : List (List Int) :=
  (List.range 3).map (fun i => (List.range 3).map (fun j =>
    (List.range 3).foldl (fun s k => s + mElem a i k * mElem b k j) 0))
/-- 3×3 transpose. -/
def mT (m : List (List Int)) : List (List Int) :=
  (List.range 3).map (fun i => (List.range 3).map (fun j => mElem m j i))
/-- 3×3 identity. -/
def I3 : List (List Int) := [[1, 0, 0], [0, 1, 0], [0, 0, 1]]
/-- 3×3 determinant (cofactor along row 0). -/
def det3 (m : List (List Int)) : Int :=
  mElem m 0 0 * (mElem m 1 1 * mElem m 2 2 - mElem m 1 2 * mElem m 2 1)
  - mElem m 0 1 * (mElem m 1 0 * mElem m 2 2 - mElem m 1 2 * mElem m 2 0)
  + mElem m 0 2 * (mElem m 1 0 * mElem m 2 1 - mElem m 1 1 * mElem m 2 0)

-- The frame change is a proper rotation, and its inverse is its transpose: the I/O round-trip is exact.
#guard det3 frameMjcToGodot == 1
#guard mMul frameMjcToGodot (mT frameMjcToGodot) == I3   -- M · Mᵀ = I
#guard mMul (mT frameMjcToGodot) frameMjcToGodot == I3   -- Mᵀ · M = I
#guard mElem (mMul frameMjcToGodot [[0], [0], [1]]) 0 0 == 0  -- M maps +Z (MuJoCo up) ...
#guard mElem (mMul frameMjcToGodot [[0], [0], [1]]) 1 0 == 1  -- ... to +Y (Godot up)

end Hidama.EntityPacket
