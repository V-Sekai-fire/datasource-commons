import RotationStar
/-!
# hidama-rot — the packet's swing-twist Int16 codes ↔ a 3×3 rotation, via RotationStar

hidama stores `rot` verbatim as three Int16 wire codes (swing rotation-vector X, swing
rotation-vector Z, twist about +Y). This bridges those codes to `RotationStar`'s matrix world
(`sinew-mocap/solve`, MIT) — the verified, canonical 3×3 ↔ swing-twist — so the packet's rotation
interoperates with the solve/6D/Kabsch machinery rather than a bespoke reimplementation.

* `codesToBasis` — dequantize the three codes and compose `swing · twist` (the same rotation
  cep's `decodeRot` builds, as a matrix).
* `basisToCodes` — decompose with `RotationStar.swingTwist` (the oracle) about +Y, read the swing
  rotation-vector off the swing matrix, and re-quantize.

Verified numerically (RotationStar's own style): `codesToBasis` is a proper rotation, and the codes
survive a round-trip within a couple of LSB away from the π-swing / ±π-twist singularities.
-/

namespace Hidama.Rot

open RotationStar (V3 M3)

def PI : Float := 3.141592653589793
def SWING_LSB_PER_RAD : Float := 32767.0 / PI
def TWIST_LSB_PER_RAD : Float := 65536.0 / (2.0 * PI)

/-- A swing rotation-vector component (radians) → Int16 code. -/
def swingCode (v : Float) : Int16 := Float.toInt16 (Float.round (v * SWING_LSB_PER_RAD))
/-- A twist angle (radians) → Int16 code, wrapped so π and -π share a code. -/
def twistCode (theta : Float) : Int16 :=
  let k : Int := (Float.round (theta * TWIST_LSB_PER_RAD)).toInt64.toInt
  Int16.ofInt (((k + 32768) % 65536) - 32768)

/-- Rodrigues: the rotation by `θ` about unit axis `u`, as its three image columns. -/
def rodM3 (u : V3) (theta : Float) : M3 :=
  let c := Float.cos theta
  let s := Float.sin theta
  let rot (v : V3) : V3 :=
    (V3.scale c v).add ((V3.cross u v).scale s) |>.add (V3.scale ((V3.dot u v) * (1.0 - c)) u)
  M3.ofCols (rot V3.ex) (rot V3.ey) (rot V3.ez)

/-- Decode the three wire codes to a rotation: `swing · twist` (twist about +Y applied first). -/
def codesToBasis (sx sz tw : Int16) : M3 :=
  let rx := Float.ofInt sx.toInt / SWING_LSB_PER_RAD
  let rz := Float.ofInt sz.toInt / SWING_LSB_PER_RAD
  let theta := Float.ofInt tw.toInt / TWIST_LSB_PER_RAD
  let ang := Float.sqrt (rx * rx + rz * rz)             -- swing angle = |rotation vector|
  let axis := if ang < 1e-9 then V3.ex else V3.unitK ⟨rx, 0.0, rz⟩
  M3.mulM (rodM3 axis ang) (rodM3 V3.ey theta)

/-- Encode a rotation to the three wire codes, decomposing with RotationStar's swing-twist about +Y
    and reading the swing rotation-vector off the swing matrix (axis from its skew part). -/
def basisToCodes (m : M3) : Int16 × Int16 × Int16 :=
  let (swing, _twist, theta) := RotationStar.swingTwist m 1   -- ax 1 = +Y
  let ang := M3.rotAngle swing M3.id
  let axRaw : V3 := ⟨swing.r2.y - swing.r1.z, swing.r0.z - swing.r2.x, swing.r1.x - swing.r0.y⟩
  let rv := V3.scale ang (V3.normalize axRaw)               -- rotation vector = angle · axis
  (swingCode rv.x, swingCode rv.z, twistCode theta)

-- ── controls (RotationStar as the oracle) ───────────────────────────────────────────────────────

private def absI (a b : Int16) : Nat := (a.toInt - b.toInt).natAbs

/-- `codesToBasis` is a proper rotation (orthonormal, det +1). -/
def isRotation (m : M3) : Bool :=
  M3.maxDiff (M3.mulM m (M3.transpose m)) M3.id < 1e-6 && Float.abs (M3.det m - 1.0) < 1e-6

/-- Codes → basis → codes recovers the codes within `tol` LSB (away from the singularities). -/
def roundTrips (c : Int16 × Int16 × Int16) (tol : Nat := 2) : Bool :=
  let d := basisToCodes (codesToBasis c.1 c.2.1 c.2.2)
  isRotation (codesToBasis c.1 c.2.1 c.2.2)
    && absI d.1 c.1 ≤ tol && absI d.2.1 c.2.1 ≤ tol && absI d.2.2 c.2.2 ≤ tol

/-- A spread of codes away from the π-swing (|swing| ≪ full scale) and ±π-twist wrap. -/
private def samples : List (Int16 × Int16 × Int16) :=
  [(0,0,0), (1000,0,0), (0,1000,0), (0,0,1000), (5000,-5000,10000),
   (-3000,7000,-20000), (8000,8000,6000), (-6000,6000,-6000), (2000,-9000,16000), (10000,-1000,25000)]

#guard samples.all (roundTrips · 2)

end Hidama.Rot
