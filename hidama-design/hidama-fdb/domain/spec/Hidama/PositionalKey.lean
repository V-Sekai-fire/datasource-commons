import Hidama.Types
import Hidama.Storage
import Hidama.Tuple
import Hidama.EntityEtnf
/-!
# hidama — the positional (Morton / Z-order) key for AOI range reads (spike 5013, M2)

The spatial key is `(zone, morton3D(normalized pos))` on the order-preserving tuple codec, so a
zone's entities spread across the keyspace (no hot storage team) and an area-of-interest query is a
**range read** over the key.

The Morton encoder and the per-axis cell containment are ported from
`V-Sekai-fire/contract-spatial-oracle` (`Shared/Types.lean`, `PredictiveBvh/core/MortonCell.lean`;
MIT, © K. S. Ernest (iFire) Lee) — the same account the toolchain gate verifies the GPU curve with.

**What "AOI box → contiguous range" really means** (a Morton box is *not* one range in general — see
contract-spatial-oracle's `CurveDuality.lean`): an AOI is covered by **octree prefix cells**, and a
depth-`d` prefix cell is the contiguous code interval `[base, base + W)` with `W = 2^(30-3d)`. Two
lemmas make the read honest and are proved below:

* `code_in_prefix` — every code in a cell lies in its prefix's `[base, base+W)` (the same div/mod
  argument as `inMortonCell_own_origin`), so the cell is one code interval; and
* `lexLt_append_left` — a shared `zone` prefix drops out of the key order, so within a zone the key
  order *is* the code order.

Together: a prefix cell is read as the single half-open key range `[posKeyOfCode zone base,
posKeyOfCode zone (base+W))` via `Txn.getRange`, then filtered to the exact box. The per-axis↔code
prefix equivalence and the big-endian order of the code bytes are pinned by `#guard`/`native_decide`
controls, in the style the tuple codec itself uses.
-/

namespace Hidama.PositionalKey

open Hidama.Storage (Txn)
open Hidama.TupleCodec (lexLt encode encElem)
open Hidama.EntityEtnf (beBytes)

-- ── Morton (Z-order), ported from contract-spatial-oracle Shared/Types.lean (MIT) ─────────────

/-- Spread the low 10 bits of `n` so bit `i` lands at position `3i`. -/
def part1by2 (n : Nat) : Nat :=
  let n := n &&& 0x3ff
  let n := (n ||| (n <<< 16)) &&& 0x030000FF
  let n := (n ||| (n <<< 8)) &&& 0x0300F00F
  let n := (n ||| (n <<< 4)) &&& 0x030C30C3
  (n ||| (n <<< 2)) &&& 0x09249249

/-- Gather every third bit back down (inverse of `part1by2`). -/
def compact1by2 (n : Nat) : Nat :=
  let n := n &&& 0x09249249
  let n := (n ||| (n >>> 2)) &&& 0x030C30C3
  let n := (n ||| (n >>> 4)) &&& 0x0300F00F
  let n := (n ||| (n >>> 8)) &&& 0x030000FF
  (n ||| (n >>> 16)) &&& 0x000003FF

/-- 30-bit 3D Morton code from three 10-bit coordinates (x leads each triple). -/
def morton3D (x y z : Nat) : Nat :=
  (part1by2 x <<< 2) ||| (part1by2 y <<< 1) ||| part1by2 z

/-- 30-bit code back to three 10-bit coordinates. -/
def morton3DInverse (m : Nat) : Nat × Nat × Nat :=
  (compact1by2 (m >>> 2), compact1by2 (m >>> 1), compact1by2 m)

/-- Normalize a scene-space µm coordinate to `[0, 1023]` (10 bits per axis). -/
def normalizeCoord (c cMin extent : Int) : Nat :=
  let raw := (c - cMin) * 1024 / (max extent 1)
  raw.toNat.min 1023

theorem normalizeCoord_range (c cMin extent : Int) : normalizeCoord c cMin extent ≤ 1023 := by
  simp only [normalizeCoord]; exact Nat.min_le_right _ _

-- ── Octree cells, ported from contract-spatial-oracle MortonCell.lean (MIT) ────────────────────

/-- Cell width in normalized units at prefix depth `d`: `2^(10-d)` per axis (≤ 10), else 1. -/
def cellWidthNorm (d : Nat) : Nat := 1 <<< (if d ≤ 10 then 10 - d else 0)

theorem cellWidthNorm_pos (d : Nat) : 0 < cellWidthNorm d := by
  unfold cellWidthNorm
  by_cases h : d ≤ 10
  · simp only [h, ite_true, Nat.shiftLeft_eq, Nat.one_mul]; exact Nat.two_pow_pos _
  · simp only [h, ite_false]; decide

def cellOrigin (n d : Nat) : Nat := (n / cellWidthNorm d) * cellWidthNorm d

/-- A point `(nx,ny,nz)` is in the depth-`d` cell at origin `(x0,y0,z0)`: a per-axis box. -/
def inMortonCell (nx ny nz d x0 y0 z0 : Nat) : Prop :=
  let w := cellWidthNorm d
  x0 ≤ nx ∧ nx < x0 + w ∧ y0 ≤ ny ∧ ny < y0 + w ∧ z0 ≤ nz ∧ nz < z0 + w

/-- A point lies in the cell snapped to its own origin (the per-axis containment). -/
theorem inMortonCell_own_origin (nx ny nz d : Nat) :
    inMortonCell nx ny nz d (cellOrigin nx d) (cellOrigin ny d) (cellOrigin nz d) := by
  simp only [inMortonCell, cellOrigin]
  have hw := cellWidthNorm_pos d
  have hx1 := Nat.div_add_mod nx (cellWidthNorm d)
  have hx2 := Nat.mod_lt nx hw
  have hy1 := Nat.div_add_mod ny (cellWidthNorm d)
  have hy2 := Nat.mod_lt ny hw
  have hz1 := Nat.div_add_mod nz (cellWidthNorm d)
  have hz2 := Nat.mod_lt nz hw
  -- bridge w*(n/w) (div_add_mod) to (n/w)*w (the goal)
  have hxc := Nat.mul_comm (cellWidthNorm d) (nx / cellWidthNorm d)
  have hyc := Nat.mul_comm (cellWidthNorm d) (ny / cellWidthNorm d)
  have hzc := Nat.mul_comm (cellWidthNorm d) (nz / cellWidthNorm d)
  refine ⟨Nat.div_mul_le_self nx _, ?_, Nat.div_mul_le_self ny _, ?_,
          Nat.div_mul_le_self nz _, ?_⟩ <;> omega

theorem cellOrigin_le_1023 (n d : Nat) (hn : n ≤ 1023) : cellOrigin n d ≤ 1023 :=
  Nat.le_trans (Nat.div_mul_le_self n _) hn

-- ── a Morton prefix cell is the contiguous code interval [base, base + W) ──────────────────────

/-- Code bits per prefix-cell side total `3d`; the cell spans `W = 2^(30-3d)` consecutive codes. -/
def codeWidth (d : Nat) : Nat := 1 <<< (30 - 3 * d)

/-- The base code of the depth-`d` prefix that `code` falls in (its top `3d` bits). -/
def prefixBase (code d : Nat) : Nat := (code >>> (30 - 3 * d)) <<< (30 - 3 * d)

theorem codeWidth_pos (d : Nat) : 0 < codeWidth d := by
  unfold codeWidth; simp only [Nat.shiftLeft_eq, Nat.one_mul]; exact Nat.two_pow_pos _

/-- Every code lies in its own prefix's contiguous interval `[base, base + W)`. This is why the
    octree cell is read as **one** key range. -/
theorem code_in_prefix (code d : Nat) :
    prefixBase code d ≤ code ∧ code < prefixBase code d + codeWidth d := by
  unfold prefixBase codeWidth
  simp only [Nat.shiftRight_eq_div_pow, Nat.shiftLeft_eq, Nat.one_mul]
  have h1 := Nat.div_add_mod code (2 ^ (30 - 3 * d))
  have h2 := Nat.mod_lt code (Nat.two_pow_pos (30 - 3 * d))
  have hc := Nat.mul_comm (2 ^ (30 - 3 * d)) (code / 2 ^ (30 - 3 * d))
  refine ⟨Nat.div_mul_le_self code _, ?_⟩
  omega

-- ── the key: (zone, code) on the order-preserving tuple codec ──────────────────────────────────

/-- The positional key for a zone and a raw 30-bit Morton code. -/
def posKeyOfCode (zone : UInt32) (code : Nat) : Key :=
  encode [beBytes 4 zone.toNat, beBytes 4 code]

/-- The positional key of a normalized point in a zone. -/
def posKey (zone : UInt32) (nx ny nz : Nat) : Key :=
  posKeyOfCode zone (morton3D nx ny nz)

/-- A shared prefix drops out of the byte-lexicographic order. -/
theorem lexLt_append_left (p a b : List UInt8) : lexLt (p ++ a) (p ++ b) = lexLt a b := by
  induction p with
  | nil => rfl
  | cons c p' ih =>
    simp only [List.cons_append, lexLt]
    simp [ih]

/-- Within one zone the key order is exactly the code order: the AOI range `[base, base+W)` on the
    code is the contiguous key range `[posKeyOfCode zone base, posKeyOfCode zone (base+W))`. -/
theorem sameZone_key_order (zone : UInt32) (c1 c2 : Nat) :
    lexLt (posKeyOfCode zone c1) (posKeyOfCode zone c2)
      = lexLt (encode [beBytes 4 c1]) (encode [beBytes 4 c2]) := by
  unfold posKeyOfCode
  -- encode [z, cᵢ] = encElem z ++ encode [cᵢ]; the common encElem z drops out
  have e1 : encode [beBytes 4 zone.toNat, beBytes 4 c1]
      = encElem (beBytes 4 zone.toNat) ++ encode [beBytes 4 c1] := rfl
  have e2 : encode [beBytes 4 zone.toNat, beBytes 4 c2]
      = encElem (beBytes 4 zone.toNat) ++ encode [beBytes 4 c2] := rfl
  rw [e1, e2, lexLt_append_left]

/-- The half-open key range a depth-`d` prefix cell is read as. -/
def cellKeyRange (zone : UInt32) (code d : Nat) : Key × Key :=
  (posKeyOfCode zone (prefixBase code d), posKeyOfCode zone (prefixBase code d + codeWidth d))

/-- The AOI read of a prefix cell: the store rows whose key is in the cell's contiguous range. -/
def aoiCell (t : Txn) (zone : UInt32) (code d : Nat) : List (Key × Val) :=
  let (lo, hi) := cellKeyRange zone code d
  Txn.getRange t lo hi

-- ── round-trip + order controls (native_decide / #guard, the tuple-codec style) ───────────────

-- The encoder round-trips (contract-spatial-oracle's gate, sampled here).
#guard morton3DInverse (morton3D 513 27 1000) == (513, 27, 1000)
#guard morton3DInverse (morton3D 0 0 0) == (0, 0, 0)
#guard morton3DInverse (morton3D 1023 1023 1023) == (1023, 1023, 1023)
#guard morton3DInverse (morton3D 1 2 4) == (1, 2, 4)
-- A point and its lower-coordinate neighbour share the depth-7 prefix cell (octree containment),
-- so their codes fall in one [base, base+W) interval read by a single range scan.
#guard prefixBase (morton3D 500 500 500) 7 == prefixBase (morton3D 501 500 500) 7
#guard decide (prefixBase (morton3D 500 500 500) 7 ≤ morton3D 501 500 500
        ∧ morton3D 501 500 500 < prefixBase (morton3D 500 500 500) 7 + codeWidth 7)
-- Big-endian code order ⇒ key order within a zone (smaller code ⇒ smaller key).
#guard lexLt (posKeyOfCode 3 1000) (posKeyOfCode 3 2000)
#guard lexLt (posKeyOfCode 3 0) (posKeyOfCode 3 1)
-- Zone dominates: every row of zone 1 sorts below every row of zone 2.
#guard lexLt (posKeyOfCode 1 0xFFFFFF) (posKeyOfCode 2 0)

end Hidama.PositionalKey
