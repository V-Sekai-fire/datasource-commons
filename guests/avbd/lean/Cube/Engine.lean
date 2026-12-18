/-
A rigid-cube engine for the cube demo: equal cubes on a floor, Godot frame (Y up, metres).

The solver is a soft-step sequential-impulse solver (Box2D v3's scheme): sub-steps, each with a warm start, one
biased solve, a position integration and one relaxing solve. Contacts come from a separating-axis test with face
clipping between cubes, and from the eight corners against the floor. Cubes have isotropic inertia, so the inverse
inertia is one number and needs no rotation.

All state lives in one FloatArray, updated in place: the body region, then the contact region.
-/
namespace Cube

-- Float literals, built once: a literal inside a function is rebuilt by Float.ofScientific on every call.
def F_0_0 : Float := 0.0
def F_2000_0 : Float := 2000.0
def F_5000_0 : Float := 5000.0
def F_0_101 : Float := 0.101
def F_0_12 : Float := 0.12
def F_0_201 : Float := 0.201
-- The harness's side pitch: a cube turned by the 5 degree start jitter, moved 2 mm, still clears its neighbour.
def F_0_222 : Float := 0.222
def F_0_03 : Float := 0.03
def F_0_1 : Float := 0.1
def F_0_11 : Float := 0.11
def F_0_175 : Float := 0.175
def F_0_21 : Float := 0.21
def F_0_22 : Float := 0.22
def F_0_24 : Float := 0.24
def F_0_25 : Float := 0.25
def F_0_35 : Float := 0.35
def F_0_4 : Float := 0.4
def F_0_5 : Float := 0.5
def F_1_0 : Float := 1.0
def F_1_0em300 : Float := 1.0e-300
def F_1_0em6 : Float := 0.000001
def F_1_0em12 : Float := 0.000000000001
def F_2_0 : Float := 2.0
def F_2_5em5 : Float := 2.5e-5
def F_3_0 : Float := 3.0
def F_4_0 : Float := 4.0

structure V3 where
  x : Float
  y : Float
  z : Float
deriving Inhabited

namespace V3
@[inline] def add (a b : V3) : V3 := ⟨a.x + b.x, a.y + b.y, a.z + b.z⟩
@[inline] def sub (a b : V3) : V3 := ⟨a.x - b.x, a.y - b.y, a.z - b.z⟩
@[inline] def scale (a : V3) (k : Float) : V3 := ⟨a.x * k, a.y * k, a.z * k⟩
@[inline] def dot (a b : V3) : Float := a.x * b.x + a.y * b.y + a.z * b.z
@[inline] def cross (a b : V3) : V3 := ⟨a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x⟩
@[inline] def neg (a : V3) : V3 := ⟨-a.x, -a.y, -a.z⟩
@[inline] def zero : V3 := ⟨F_0_0, F_0_0, F_0_0⟩
@[inline] def get (a : V3) (k : Nat) : Float := match k with | 0 => a.x | 1 => a.y | _ => a.z
end V3

instance : Add V3 := ⟨V3.add⟩
instance : Sub V3 := ⟨V3.sub⟩
instance : HMul V3 Float V3 := ⟨V3.scale⟩
instance : Neg V3 := ⟨V3.neg⟩

/-- A rotation as its first two columns, the body's x and y axes in world space (the 6D basis); the third column is
    their cross product. A rotation is an element of SO(3), so it is a matrix here, never a quaternion, which covers
    SO(3) twice. After sinew-mocap/solve core/rotation-star (`M3.of6D`, `orthonormalize`). -/
structure Basis where
  c0 : V3
  c1 : V3
deriving Inhabited

namespace Basis
@[inline] def c2 (b : Basis) : V3 := b.c0.cross b.c1
def identity : Basis := ⟨⟨F_1_0, F_0_0, F_0_0⟩, ⟨F_0_0, F_1_0, F_0_0⟩⟩

/-- R v: v in body space to world space. -/
@[inline] def apply (b : Basis) (v : V3) : V3 := b.c0 * v.x + b.c1 * v.y + b.c2 * v.z

/-- Rᵀ v: v in world space to body space. -/
@[inline] def applyInverse (b : Basis) (v : V3) : V3 := ⟨b.c0.dot v, b.c1.dot v, b.c2.dot v⟩

@[inline] def axis (b : Basis) (k : Nat) : V3 := match k with | 0 => b.c0 | 1 => b.c1 | _ => b.c2

/-- Gram–Schmidt on the two columns (rotation-star's of6D), so rounding never leaves SO(3). -/
@[inline] def orthonormal (a b : V3) : Basis :=
  let c0 := a * (F_1_0 / (a.dot a).sqrt)
  let c1 := b - c0 * c0.dot b
  ⟨c0, c1 * (F_1_0 / (c1.dot c1).sqrt)⟩

/-- v turned about the unit axis k by the angle with this cosine and sine (Rodrigues). -/
@[inline] def rodrigues (k v : V3) (c sn : Float) : V3 := v * c + k.cross v * sn + k * (k.dot v * (F_1_0 - c))

/-- exp([d]×) R: the basis turned by the rotation vector d in world space, along the geodesic. -/
@[inline] def turn (b : Basis) (d : V3) : Basis :=
  let angle := (d.dot d).sqrt
  if angle < F_1_0em12 then b else
  let k := d * (F_1_0 / angle)
  let c := angle.cos
  let sn := angle.sin
  orthonormal (rodrigues k b.c0 c sn) (rodrigues k b.c1 c sn)

/-- log(A Bᵀ): the rotation vector that turns b onto a. With A Bᵀ = Σ aₖ bₖᵀ, Σ bₖ × aₖ = 2 sin θ n and
    Σ aₖ · bₖ = 1 + 2 cos θ; near a half turn the axis comes from the symmetric part instead. -/
def rotationVector (a b : Basis) : V3 := Id.run do
  let v := b.c0.cross a.c0 + b.c1.cross a.c1 + b.c2.cross a.c2
  let cosine := F_0_5 * (a.c0.dot b.c0 + a.c1.dot b.c1 + a.c2.dot b.c2 - F_1_0)
  let sine := F_0_5 * (v.dot v).sqrt
  if sine < F_1_0em6 && cosine > F_0_0 then return v * F_0_5
  let angle := Float.atan2 sine cosine
  if sine >= F_1_0em6 then return v * (angle / (F_2_0 * sine))
  -- A half turn: with M = A Bᵀ, (M + Mᵀ)/2 = cos θ I + (1 - cos θ) n nᵀ; n is the column of its largest diagonal
  -- entry, signed along v.
  let m (r c : Nat) : Float :=
    F_0_5 * ((a.axis 0).get r * (b.axis 0).get c + (a.axis 1).get r * (b.axis 1).get c + (a.axis 2).get r * (b.axis 2).get c
      + (a.axis 0).get c * (b.axis 0).get r + (a.axis 1).get c * (b.axis 1).get r + (a.axis 2).get c * (b.axis 2).get r)
  let k := if m 0 0 >= m 1 1 && m 0 0 >= m 2 2 then 0 else if m 1 1 >= m 2 2 then 1 else 2
  let column : V3 := ⟨m 0 k, m 1 k, m 2 k⟩ - (if k == 0 then ⟨cosine, F_0_0, F_0_0⟩ else if k == 1 then ⟨F_0_0, cosine, F_0_0⟩ else ⟨F_0_0, F_0_0, cosine⟩)
  let n := column * (F_1_0 / (column.dot column).sqrt)
  let n := if n.dot v < F_0_0 then -n else n
  return n * angle

/-- The basis of a unit quaternion {w, x, y, z}: only at the netphysd ABI, whose HOLD and PLACE ops carry one. A zero
    or non-finite quaternion gives none. -/
def ofQuaternion (w x y z : Float) : Option Basis :=
  let n2 := w * w + x * x + y * y + z * z
  if n2.isNaN || n2.isInf || n2 <= F_1_0em12 then none else
  let k := F_2_0 / n2
  some (orthonormal ⟨F_1_0 - k * (y * y + z * z), k * (x * y + w * z), k * (x * z - w * y)⟩
    ⟨k * (x * y - w * z), F_1_0 - k * (x * x + z * z), k * (y * z + w * x)⟩)
end Basis


-- Cube constants.
def HALF : Float := 0.1
/-- The floor body's half thickness: its top lies this far above its centre. -/
def FLOOR_HALF : Float := 0.1
def BOUND : Float := 0.17320508075688773 -- HALF * sqrt 3
def MASS : Float := 4.0 -- 0.2^3 m^3 at density 500
def MOMENT : Float := 0.02666666666666667 -- MASS * (0.2^2 + 0.2^2) / 12, the same about every axis
def FRICTION : Float := 1.0
def GRAVITY : Float := -9.81
def DT : Float := 0.015625

-- AVBD (Giles et al. 2025, after savant117/avbd-demo3d): its defaults, with the collision margin scaled from
-- the demo's 1 m boxes to these 0.2 m cubes.
-- No-interpenetration gate 2026-12-07 (spike/preserve): at (3, 3e5) a resting cube sank 1.4 mm, the 8-tower 8.4 mm, a
-- 7 m/s throw 21 mm; (10, 3e6) keeps all under 0.6 mm and every frontier level 8/8, the 125 block at 0.72 ms.
def ITERATIONS : Nat := 10
-- MuJoCo oracle 2026-12-07: 0.99 left about 1 mm of sag per contact layer; 0.9 passes every level 8/8.
def ALPHA : Float := 0.9 -- stabilisation: share of the step-start error kept
-- Penalty ramp and floor; frontier harness 2026-12-06: (1e5, 1) passed the person-on-a-chair 5/8, (3e5, 1e3) passes
-- every level 8/8 and 16/16 held-out chair seeds; 1e4 lost the 8-tower, 1e6 the chair.
def BETA : Float := 3000000.0
def GAMMA : Float := 0.999 -- warm-start decay
def PENALTY_MIN : Float := 1000.0
def PENALTY_MAX : Float := 10000000000.0
def MARGIN : Float := 0.002
-- The depth a resting contact settles at. The demo used the margin (2 mm per stacked layer against MuJoCo's 0.04).
def REST_DEPTH : Float := 0.0005
def STICK_THRESHOLD : Float := 0.00001

-- Body record: p 0..2, rotation 3..8 (columns c0, c1), v 9..11, w 12..14, initial p 15..17, initial rotation 18..23,
-- inertial p 24..26, inertial rotation 27..32, previous v 33..35, mass 36, moment 37, cell 38..40. The floor is the
-- static body (mass 0) after the cubes. Positions are local to the body's cell (integer metres): absolute is cell +
-- local, exact over the wire's Int64-micrometre range, and pairs use (cell b - cell a) + (local b - local a).
-- guest/cube_layout.h holds the same layout for the hosts.
def BS : Nat := 41
def ROTATION : Nat := 3
def VELOCITY : Nat := 9
def SPIN : Nat := 12
def START : Nat := 15
def START_ROTATION : Nat := 18
def INERTIAL : Nat := 24
def INERTIAL_ROTATION : Nat := 27
def PREVIOUS_VELOCITY : Nat := 33
def MASS_SLOT : Nat := 36
def MOMENT_SLOT : Nat := 37
def CELL : Nat := 38
-- Contact record: a 0, b 1, basis rows n 2..4 (from b to a), t1 5..7, t2 8..10, rA 11..13 and rB 14..16 in
-- body space, C0 17..19, penalty 20..22, lambda 23..25, stick 26, friction 27.
def CS : Nat := 46

@[inline] def rd3 (s : FloatArray) (o : Nat) : V3 := ⟨s.get! o, s.get! (o + 1), s.get! (o + 2)⟩
@[inline] def wr3 (s : FloatArray) (o : Nat) (v : V3) : FloatArray := ((s.set! o v.x).set! (o + 1) v.y).set! (o + 2) v.z
/-- Body b's position less body a's, through their cells. -/
@[inline] def cellDelta (s : FloatArray) (a b : Nat) (axis : Nat) : Float :=
  (s.get! (b * BS + CELL + axis) - s.get! (a * BS + CELL + axis)) + (s.get! (b * BS + axis) - s.get! (a * BS + axis))

@[inline] def rdB (s : FloatArray) (o : Nat) : Basis := ⟨rd3 s o, rd3 s (o + 3)⟩
@[inline] def wrB (s : FloatArray) (o : Nat) (b : Basis) : FloatArray := wr3 (wr3 s o b.c0) (o + 3) b.c1
@[inline] def push3 (s : FloatArray) (v : V3) : FloatArray := ((s.push v.x).push v.y).push v.z


@[specialize] partial def forRange (f : FloatArray → Nat → FloatArray) (i n : Nat) (s : FloatArray) : FloatArray :=
  if i < n then forRange f (i + 1) n (f s i) else s

@[inline] def toIndex (x : Float) : Nat := x.toUInt64.toNat

/-- Start positions; the first four layouts are the MuJoCo guest's, its Z-up (x, y, z) mapped to (x, z, -y). -/
def startPosition (i count layout : Nat) : V3 :=
  let fi := i.toFloat
  let (x, y, z) : Float × Float × Float :=
    match layout with
    | 3 =>
      let c := 16
      (((i % c).toFloat - (c / 2).toFloat) * F_0_5, ((i / c).toFloat - F_4_0) * F_0_5, F_0_1)
    | 2 => ((fi - (count.toFloat - F_1_0) * F_0_5) * F_0_4, F_0_0, F_0_1)
    | 1 =>
      if i + 1 == count then (-F_3_0, F_0_0, F_0_11)
      else
        let c := 12
        let rows := (count + c - 1) / c
        (((i % c).toFloat - (c / 2).toFloat) * F_0_24,
         (((i / c) % c).toFloat - (rows / 2).toFloat) * F_0_24,
         F_0_11 + (i / (c * c)).toFloat * F_0_22)
    | 4 =>
      let c := 32
      let level := i / (c * c)
      let offset := if level % 2 == 1 then F_0_1 else F_0_0
      (((i % c).toFloat - (c / 2).toFloat) * F_0_21 + offset,
       (((i / c) % c).toFloat - (c / 2).toFloat) * F_0_21 + offset,
       F_0_11 + level.toFloat * F_0_21)
    | _ =>
      let c := 4
      (((i % c).toFloat - F_2_0) * F_0_35 + F_0_175, ((i / c).toFloat - F_2_0) * F_0_35 + F_0_175, F_0_25)
  ⟨x, z, -y⟩

/-- Per cube in World.hand: position, then the rotation's columns c0 and c1. -/
def HAND : Nat := 9
/-- Per cube in World.targets: driven flag, absolute position, rotation columns c0 and c1. -/
def TARGET : Nat := 10

structure World where
  s : FloatArray
  count : Nat
  contacts : Nat
  /-- Last step's manifolds as int32, bucketed by their first body by the contact kernel's counting sort: offsets
      per body, then (b, first contact, contact count); the kernel matches against them. -/
  manifolds : ByteArray
  island : Array Nat
  contactsLastStep : Nat
  forced : Array Bool
  held : Array Bool
  hand : FloatArray -- per cube: position 3, rotation columns c0 and c1 (HAND)
  /-- Solver parameters; a frontier-harness reset can plant a defect in them. -/
  iterations : Nat := ITERATIONS
  margin : Float := MARGIN
  gravity : Float := GRAVITY
  /-- The penalty ramp and floor (Eqs. 16, 19); the harness varies them. -/
  beta : Float := BETA
  penaltyMin : Float := PENALTY_MIN
  /-- Iterate in the Slang kernel (true) or in Lean, the oracle (false). -/
  kernel : Bool := true
  /-- Last step's contact records, 46 floats each as float bytes: they stay float between the kernels. -/
  records : ByteArray := ByteArray.empty
  /-- Last step's floor contacts per cube, (first, count) as int32 bytes, which the contact kernel matches against. -/
  floorRanges : ByteArray := ByteArray.empty
  /-- Ticks each cube has stayed under the sleep speeds; an island whose cubes all reach SLEEP_TICKS sleeps. -/
  quiet : Array Nat := #[]
  /-- Driven cubes' predicted poses, TARGET per cube: driven flag, absolute position, rotation columns c0 and c1; the solve
      projects them out of contact instead of integrating velocity. Empty when no cube is driven. -/
  targets : FloatArray := FloatArray.empty
  /-- Island sleep on (the bench's AVBD_SLEEP=1, and the live world). -/
  sleep : Bool := false
  /-- Per cube, the speed of its hand (m/s) from the hand's pushed velocity; empty when no hold sample carried it. -/
  handSpeed : FloatArray := FloatArray.empty
  /-- Last tick's hands (HAND per cube) and which cubes they held, so a held cube turns with its hand's own turn. -/
  handBefore : FloatArray := FloatArray.empty
  heldBefore : Array Bool := #[]

@[inline] def pushB (s : FloatArray) (b : Basis) : FloatArray := push3 (push3 s b.c0) b.c1

def pushBody (s : FloatArray) (cell p : V3) (q : Basis) (mass moment : Float) : FloatArray := Id.run do
  let mut s := push3 s p
  s := pushB s q
  s := push3 (push3 s V3.zero) V3.zero
  s := push3 s p
  s := pushB s q
  s := push3 s p
  s := pushB s q
  s := push3 s V3.zero
  return push3 ((s.push mass).push moment) cell

def SPLITMIX_GAMMA : UInt64 := 0x9E3779B97F4A7C15
def SPLITMIX_M1 : UInt64 := 0xBF58476D1CE4E5B9
def SPLITMIX_M2 : UInt64 := 0x94D049BB133111EB
def F_YAW_UNIT : Float := 0.000017453292519943296 -- one millidegree in radians
def F_MICROMETRE : Float := 0.000001

/-- splitmix64; the frontier harness's seed jitter, the same integers in every guest. -/
@[inline] def splitmix (x : UInt64) : UInt64 :=
  let z := x + SPLITMIX_GAMMA
  let z := (z ^^^ (z >>> 30)) * SPLITMIX_M1
  let z := (z ^^^ (z >>> 27)) * SPLITMIX_M2
  z ^^^ (z >>> 31)

/-- Seed jitter of cube i: x and z within 2 mm, yaw within 5 degrees. Seed 0 is no jitter. -/
def jitter (seed i : Nat) : V3 × Basis :=
  if seed == 0 then (V3.zero, Basis.identity)
  else
    let r := splitmix (seed.toUInt64 * 1000003 + i.toUInt64)
    let dx := ((r % 4001).toNat.toFloat - F_2000_0) * F_MICROMETRE
    let dz := (((r >>> 16) % 4001).toNat.toFloat - F_2000_0) * F_MICROMETRE
    let yaw := (((r >>> 32) % 10001).toNat.toFloat - F_5000_0) * F_YAW_UNIT
    (⟨dx, F_0_0, dz⟩, ⟨⟨yaw.cos, F_0_0, -yaw.sin⟩, ⟨F_0_0, F_1_0, F_0_0⟩⟩)

/-- Layout 7, a person seated on a chair, both of cubes (the rider-on-a-vehicle case, like a moped or a train seat):
    (x, level, z) per cube, x and z in half-cube steps from the seat's centre, z positive towards the back. The chair
    is legs, seat, back and armrests (32 cubes); the person is thighs on the seat, shins to the floor in front, torso,
    arms on the armrests and a head (23 cubes). Every cube stands on a cube or the floor, so it all rests as one
    island. -/
def CHAIR_PERSON : Array (Int × Nat × Int) := Id.run do
  let mut out : Array (Int × Nat × Int) := #[]
  -- The chair: legs and seat, back, armrests.
  for level in [0:3] do
    for x in [-1, 1] do
      for z in [-1, 1] do out := out.push (x, level, z)
  for level in [0:6] do
    for x in [-1, 1] do out := out.push (x, level, 3)
  for level in [0:4] do
    for x in [-3, 3] do out := out.push (x, level, 1)
  -- The person: thighs, shins, torso, arms, head.
  for x in [-1, 1] do
    for z in [-1, 1] do out := out.push (x, 3, z)
  for level in [0:4] do
    for x in [-1, 1] do out := out.push (x, level, -3)
  for level in [4:7] do
    for x in [-1, 1] do out := out.push (x, level, 1)
  for level in [4:6] do
    for x in [-3, 3] do out := out.push (x, level, 1)
  out := out.push (0, 7, 1)
  return out

/-- Cube i of a side^3 block (side the cube root of count), 2 cm vertical gaps. -/
def blockPosition (i count : Nat) : V3 :=
  let side := (List.range 33).foldl (fun a k => if k * k * k <= count then k else a) 1
  let x := i % side
  let z := (i / side) % side
  let y := i / (side * side)
  ⟨(x.toFloat - (side - 1).toFloat * F_0_5) * F_0_222, F_0_12 + y.toFloat * F_0_22,
   (z.toFloat - (side - 1).toFloat * F_0_5) * F_0_222⟩

/-- Layout 8, the scaled-down CPK world: players of 20 cubes each (a 2 x 2 x 5 stack, 2 cm vertical gaps), on a
    square grid 2 m apart. -/
def cpkPosition (i count : Nat) : V3 :=
  let players := (count + 19) / 20
  let side := (List.range 1025).foldl (fun a k => if (k - 1) * (k - 1) < players then k else a) 1
  let p := i / 20
  let k := i % 20
  let px := (p % side).toFloat - (side - 1).toFloat * F_0_5
  let pz := (p / side).toFloat - (side - 1).toFloat * F_0_5
  ⟨px * 2.0 + ((k % 2).toFloat - F_0_5) * F_0_222, F_0_12 + (k / 4).toFloat * F_0_22,
   pz * 2.0 + (((k / 2) % 2).toFloat - F_0_5) * F_0_222⟩

/-- Layouts 5 (a tower), 6 (a cube block), 7 (CHAIR_PERSON) and 8 (cpkPosition) for the frontier harness: 2 cm
    vertical gaps, so a frozen solver fails. -/
def harnessPosition (i count layout : Nat) : V3 :=
  if layout == 8 then cpkPosition i count
  else if layout == 7 then
    let (x, level, z) := CHAIR_PERSON[i]!
    -- 1 cm side gaps, so neighbouring columns (the torso and the chair back) settle without rubbing; 5 mm vertical
    -- gaps, a seated rider rather than a drop test (a frozen solver still falls through, a wide margin still floats).
    ⟨Float.ofInt x * F_0_5 * F_0_222, 0.105 + level.toFloat * 0.205, Float.ofInt z * F_0_5 * F_0_222⟩
  else if layout == 5 then ⟨F_0_0, F_0_12 + i.toFloat * F_0_22, F_0_0⟩
  else blockPosition i count

/-- Defects the harness plants to check that its lanes catch them: 1 no solver iterations, 2 a 3 cm margin,
    3 gravity upward. -/
def reset (count layout : Nat) (seed : Nat := 0) (defect : Nat := 0) (kernel : Bool := true)
    (originUm : Int × Int × Int := (0, 0, 0)) : World := Id.run do
  -- The origin's whole metres become every body's cell, the rest its local part.
  let cell : V3 := ⟨(originUm.1.fdiv 1000000).toFloat, (originUm.2.1.fdiv 1000000).toFloat, (originUm.2.2.fdiv 1000000).toFloat⟩
  let origin : V3 := ⟨(originUm.1.fmod 1000000).toFloat * F_MICROMETRE, (originUm.2.1.fmod 1000000).toFloat * F_MICROMETRE,
    (originUm.2.2.fmod 1000000).toFloat * F_MICROMETRE⟩
  let count := if layout == 7 then CHAIR_PERSON.size else max 1 (min 16384 count)
  let mut s := FloatArray.emptyWithCapacity ((count + 1) * BS + count * 8 * CS)
  for i in [0:count] do
    let base := if layout >= 5 && layout <= 8 then harnessPosition i count layout else startPosition i count layout
    let (d, q) := jitter seed i
    s := pushBody s cell (origin + (base + d)) q MASS MOMENT
  s := pushBody s cell (origin + ⟨F_0_0, -FLOOR_HALF, F_0_0⟩) Basis.identity F_0_0 F_0_0
  let iterations := if defect == 1 then 0 else ITERATIONS
  let margin := if defect == 2 then F_0_03 else MARGIN
  let gravity := if defect == 3 then -GRAVITY else GRAVITY
  let world : World := World.mk s count 0 ByteArray.empty (Array.range count) 0
    (Array.replicate count false) (Array.replicate count false) (FloatArray.mk (Array.replicate (count * HAND) F_0_0))
    iterations margin gravity BETA PENALTY_MIN kernel ByteArray.empty ByteArray.empty (Array.replicate count 0) FloatArray.empty false FloatArray.empty FloatArray.empty #[]
  return world

/-! ## Contacts -/

@[extern "cube_float_prefix"] opaque floatPrefix (s : @& FloatArray) (n capacity : USize) : FloatArray

/-- The contact kernel: the cube-cube narrowphase of the candidate pairs (packed a * 65536 + b, a < b), the floor
    narrowphase after them, then every record. Returns the records, each cube's floor contacts (first, count), and
    the touching pairs' manifolds, sorted. -/
@[extern "cube_build_contacts"] opaque buildContacts (s : @& FloatArray) (old oldFloor oldManifolds : @& ByteArray)
  (pairs : @& Array Nat) (count oldContacts : USize) (params : @& FloatArray) : ByteArray × ByteArray × ByteArray

/-- Carries each body's whole metres past 1024 m into its cell (guest/cube_layout.h). -/
@[extern "cube_carry_cells"] opaque carryCells (s : FloatArray) (bodies : USize) : FloatArray

/-- The records as doubles after the body state, for the oracle, and back. -/
@[extern "cube_append_records"] opaque appendRecords (s : FloatArray) (records : @& ByteArray) : FloatArray
@[extern "cube_records_of"] opaque recordsOf (s : @& FloatArray) (start n : USize) : ByteArray

def contactParams (margin penaltyMin gravity : Float) : FloatArray :=
  -- Defect 2's wide margin is also its rest depth, so the planted sag still shows.
  ⟨#[margin, penaltyMin, PENALTY_MAX, ALPHA, GAMMA, FRICTION, F_2_5em5, BOUND, HALF, FLOOR_HALF, DT, gravity,
     if margin > MARGIN then margin else REST_DEPTH]⟩

/-! ## Solver -/

/-- The 6x6 system of one body: lower triangles of the linear and angular blocks, the full angular-by-linear
    block, and the right-hand sides. -/
structure System where
  l00 : Float
  l10 : Float
  l11 : Float
  l20 : Float
  l21 : Float
  l22 : Float
  a00 : Float
  a10 : Float
  a11 : Float
  a20 : Float
  a21 : Float
  a22 : Float
  c00 : Float
  c01 : Float
  c02 : Float
  c10 : Float
  c11 : Float
  c12 : Float
  c20 : Float
  c21 : Float
  c22 : Float
  bl : V3
  ba : V3

/-- Stamps one constraint row (linear Jacobian jl, angular ja, stiffness k, force f) into the system. -/
@[inline] def System.stamp (m : System) (jl ja : V3) (k f : Float) : System :=
  { l00 := m.l00 + k * jl.x * jl.x, l10 := m.l10 + k * jl.y * jl.x, l11 := m.l11 + k * jl.y * jl.y
    l20 := m.l20 + k * jl.z * jl.x, l21 := m.l21 + k * jl.z * jl.y, l22 := m.l22 + k * jl.z * jl.z
    a00 := m.a00 + k * ja.x * ja.x, a10 := m.a10 + k * ja.y * ja.x, a11 := m.a11 + k * ja.y * ja.y
    a20 := m.a20 + k * ja.z * ja.x, a21 := m.a21 + k * ja.z * ja.y, a22 := m.a22 + k * ja.z * ja.z
    c00 := m.c00 + k * ja.x * jl.x, c01 := m.c01 + k * ja.x * jl.y, c02 := m.c02 + k * ja.x * jl.z
    c10 := m.c10 + k * ja.y * jl.x, c11 := m.c11 + k * ja.y * jl.y, c12 := m.c12 + k * ja.y * jl.z
    c20 := m.c20 + k * ja.z * jl.x, c21 := m.c21 + k * ja.z * jl.y, c22 := m.c22 + k * ja.z * jl.z
    bl := m.bl + jl * f, ba := m.ba + ja * f }

/-- LDL^T solve of the 6x6 SPD system for (x_lin, x_ang) with right-hand side (bl, ba), as the demo does. -/
@[inline] def System.solve (m : System) (bl ba : V3) : V3 × V3 :=
  let A11 := m.l00
  let A21 := m.l10
  let A22 := m.l11
  let A31 := m.l20
  let A32 := m.l21
  let A33 := m.l22
  let A41 := m.c00
  let A42 := m.c01
  let A43 := m.c02
  let A44 := m.a00
  let A51 := m.c10
  let A52 := m.c11
  let A53 := m.c12
  let A54 := m.a10
  let A55 := m.a11
  let A61 := m.c20
  let A62 := m.c21
  let A63 := m.c22
  let A64 := m.a20
  let A65 := m.a21
  let A66 := m.a22
  let L21 := A21 / A11
  let L31 := A31 / A11
  let L41 := A41 / A11
  let L51 := A51 / A11
  let L61 := A61 / A11
  let D1 := A11
  let D2 := A22 - L21 * L21 * D1
  let L32 := (A32 - L21 * L31 * D1) / D2
  let L42 := (A42 - L21 * L41 * D1) / D2
  let L52 := (A52 - L21 * L51 * D1) / D2
  let L62 := (A62 - L21 * L61 * D1) / D2
  let D3 := A33 - (L31 * L31 * D1 + L32 * L32 * D2)
  let L43 := (A43 - L31 * L41 * D1 - L32 * L42 * D2) / D3
  let L53 := (A53 - L31 * L51 * D1 - L32 * L52 * D2) / D3
  let L63 := (A63 - L31 * L61 * D1 - L32 * L62 * D2) / D3
  let D4 := A44 - (L41 * L41 * D1 + L42 * L42 * D2 + L43 * L43 * D3)
  let L54 := (A54 - L41 * L51 * D1 - L42 * L52 * D2 - L43 * L53 * D3) / D4
  let L64 := (A64 - L41 * L61 * D1 - L42 * L62 * D2 - L43 * L63 * D3) / D4
  let D5 := A55 - (L51 * L51 * D1 + L52 * L52 * D2 + L53 * L53 * D3 + L54 * L54 * D4)
  let L65 := (A65 - L51 * L61 * D1 - L52 * L62 * D2 - L53 * L63 * D3 - L54 * L64 * D4) / D5
  let D6 := A66 - (L61 * L61 * D1 + L62 * L62 * D2 + L63 * L63 * D3 + L64 * L64 * D4 + L65 * L65 * D5)
  let y1 := bl.x
  let y2 := bl.y - L21 * y1
  let y3 := bl.z - L31 * y1 - L32 * y2
  let y4 := ba.x - L41 * y1 - L42 * y2 - L43 * y3
  let y5 := ba.y - L51 * y1 - L52 * y2 - L53 * y3 - L54 * y4
  let y6 := ba.z - L61 * y1 - L62 * y2 - L63 * y3 - L64 * y4 - L65 * y5
  let z1 := y1 / D1
  let z2 := y2 / D2
  let z3 := y3 / D3
  let z4 := y4 / D4
  let z5 := y5 / D5
  let z6 := y6 / D6
  let xa2 := z6
  let xa1 := z5 - L65 * xa2
  let xa0 := z4 - L54 * xa1 - L64 * xa2
  let xl2 := z3 - L43 * xa0 - L53 * xa1 - L63 * xa2
  let xl1 := z2 - L32 * xl2 - L42 * xa0 - L52 * xa1 - L62 * xa2
  let xl0 := z1 - L21 * xl1 - L31 * xl2 - L41 * xa0 - L51 * xa1 - L61 * xa2
  (⟨xl0, xl1, xl2⟩, ⟨xa0, xa1, xa2⟩)

/-- One contact's world anchors, constraint value C (Taylor-expanded about the step start, Sec. 4) and clamped
    force F. Returns (rA world, rB world, C, F, friction scale, friction bound). -/
@[inline] def evaluate (s : FloatArray) (o oa ob : Nat) : V3 × V3 × Float × Float :=
  let n := rd3 s (o + 2)
  let t1 := rd3 s (o + 5)
  let t2 := rd3 s (o + 8)
  let dla := rd3 s oa - rd3 s (oa + START)
  let dlb := rd3 s ob - rd3 s (ob + START)
  let daa := Basis.rotationVector (rdB s (oa + ROTATION)) (rdB s (oa + START_ROTATION))
  let dab := Basis.rotationVector (rdB s (ob + ROTATION)) (rdB s (ob + START_ROTATION))
  let c0 := rd3 s (o + 17)
  let row (j : V3) (jA jB : Nat) (c0 : Float) : Float :=
    c0 * (F_1_0 - ALPHA) + j.dot dla + (rd3 s (o + jA)).dot daa - j.dot dlb - (rd3 s (o + jB)).dot dab
  let c : V3 := ⟨row n 28 37 c0.x, row t1 31 40 c0.y, row t2 34 43 c0.z⟩
  let k := rd3 s (o + 20)
  let l := rd3 s (o + 23)
  let fn := min (k.x * c.x + l.x) F_0_0
  let f1 := k.y * c.y + l.y
  let f2 := k.z * c.z + l.z
  let bound := fn.abs * s.get! (o + 27)
  let scale := (f1 * f1 + f2 * f2).sqrt
  let (f1, f2) := if scale > bound && scale > F_0_0 then (f1 * (bound / scale), f2 * (bound / scale)) else (f1, f2)
  (c, ⟨fn, f1, f2⟩, scale, bound)

/-- Stamps the contacts of body i (the slice [first, last) of the body-to-contact list) into its system. -/
partial def gather (s : FloatArray) (base i : Nat) (list : Array Nat) (k last : Nat) (m : System) : System :=
  if k >= last then m
  else
    let c := list[k]!
    let o := base + c * CS
    let a := toIndex (s.get! o)
    let b := toIndex (s.get! (o + 1))
    let (_, f, _, _) := evaluate s o (a * BS) (b * BS)
    let n := rd3 s (o + 2)
    let t1 := rd3 s (o + 5)
    let t2 := rd3 s (o + 8)
    let pen := rd3 s (o + 20)
    let m := if a == i then
        ((m.stamp n (rd3 s (o + 28)) pen.x f.x).stamp t1 (rd3 s (o + 31)) pen.y f.y).stamp t2 (rd3 s (o + 34)) pen.z f.z
      else
        ((m.stamp (-n) (-rd3 s (o + 37)) pen.x f.x).stamp (-t1) (-rd3 s (o + 40)) pen.y f.y).stamp (-t2) (-rd3 s (o + 43)) pen.z f.z
    gather s base i list (k + 1) last m

/-- The primal update of body i (Eqs. 4-6). -/
def primal (base : Nat) (offsets list : Array Nat) (s : FloatArray) (i : Nat) : FloatArray :=
  let o := i * BS
  let mass := s.get! (o + MASS_SLOT)
  let moment := s.get! (o + MOMENT_SLOT)
  let inverseH2 := F_1_0 / (DT * DT)
  let ml := mass * inverseH2
  let ma := moment * inverseH2
  let q := rdB s (o + ROTATION)
  let m : System := ⟨ml, F_0_0, ml, F_0_0, F_0_0, ml, ma, F_0_0, ma, F_0_0, F_0_0, ma, F_0_0, F_0_0, F_0_0, F_0_0, F_0_0, F_0_0, F_0_0, F_0_0, F_0_0,
    (rd3 s o - rd3 s (o + INERTIAL)) * ml, Basis.rotationVector q (rdB s (o + INERTIAL_ROTATION)) * ma⟩
  let m := gather s base i list offsets[i]! offsets[i + 1]! m
  let (dl, da) := m.solve (-m.bl) (-m.ba)
  wrB (wr3 s o (rd3 s o + dl)) (o + ROTATION) (q.turn da)

def F_WIRE_QUANTUM : Float := 0.000001

/-- Whether any body moved a wire quantum between two states: its centre, or a corner turned by its rotation. -/
def movedAQuantum (a b : FloatArray) (count : Nat) : Bool := Id.run do
  for i in [0:count] do
    let o := i * BS
    let d := rd3 b o - rd3 a o
    let r := Basis.rotationVector (rdB b (o + ROTATION)) (rdB a (o + ROTATION)) * BOUND
    if d.dot d >= F_WIRE_QUANTUM * F_WIRE_QUANTUM || r.dot r >= F_WIRE_QUANTUM * F_WIRE_QUANTUM then return true
  return false

/-- The dual update of one contact (Eqs. 11, 16). -/
def dual (beta : Float) (base : Nat) (s : FloatArray) (c : Nat) : FloatArray :=
  let o := base + c * CS
  let a := toIndex (s.get! o)
  let b := toIndex (s.get! (o + 1))
  let (cv, f, scale, bound) := evaluate s o (a * BS) (b * BS)
  let s := wr3 s (o + 23) f
  let k := rd3 s (o + 20)
  let s := if f.x < F_0_0 then s.set! (o + 20) (min (k.x + beta * cv.x.abs) PENALTY_MAX) else s
  if scale <= bound then
    let s := (s.set! (o + 21) (min (k.y + beta * cv.y.abs) PENALTY_MAX)).set! (o + 22) (min (k.z + beta * cv.z.abs) PENALTY_MAX)
    s.set! (o + 26) (if (cv.y * cv.y + cv.z * cv.z).sqrt < STICK_THRESHOLD then F_1_0 else F_0_0)
  else s

/-- Inertial targets and the adaptive warm start of body i (Eq. 2, and the VBD warm start). -/
def beginStep (gravity : Float) (s : FloatArray) (i : Nat) : FloatArray :=
  let o := i * BS
  let p := rd3 s o
  let q := rdB s (o + ROTATION)
  let v := rd3 s (o + VELOCITY)
  let w := rd3 s (o + SPIN)
  let accel := (v.y - s.get! (o + PREVIOUS_VELOCITY + 1)) / DT
  let weight := max F_0_0 (min F_1_0 (-accel / gravity.abs))
  let weight := if weight == weight then weight else F_0_0
  let g : V3 := ⟨F_0_0, gravity, F_0_0⟩
  let turned := q.turn (w * DT)
  let s := wr3 s (o + INERTIAL) (p + v * DT + g * (DT * DT))
  let s := wrB s (o + INERTIAL_ROTATION) turned
  let s := wrB (wr3 s (o + START) p) (o + START_ROTATION) q
  wrB (wr3 s o (p + v * DT + g * (weight * DT * DT))) (o + ROTATION) turned

/-- Velocities from the positions (BDF1). -/
def endStep (s : FloatArray) (i : Nat) : FloatArray :=
  let o := i * BS
  let s := wr3 s (o + PREVIOUS_VELOCITY) (rd3 s (o + VELOCITY))
  let s := wr3 s (o + VELOCITY) ((rd3 s o - rd3 s (o + START)) * (F_1_0 / DT))
  wr3 s (o + SPIN) (Basis.rotationVector (rdB s (o + ROTATION)) (rdB s (o + START_ROTATION)) * (F_1_0 / DT))

def ISLAND_REACH : Float := 2.0 * (0.1 + 0.06)

/-- The broadphase (guest/avbd_contacts_host.cpp): half-metre grid cells by counting sort, each body against its 27
    neighbouring cells. Returns the candidate contact pairs (a * 65536 + b, a < b) within reach and bounding spheres,
    and each cube's island representative (its smallest body) over the ISLAND_REACH boxes. -/
@[extern "cube_broadphase"] opaque broadphase (s : @& FloatArray) (count : USize) (reach islandReach bound dt : Float)
  : Array Nat × Array Nat

/-- The Slang kernel (slang/AvbdSlang/Solve.lean, compiled by slangc): the same iterations on float deltas. -/
@[extern "cube_avbd_solve"] opaque avbdSolve (s : FloatArray) (records : ByteArray) (count contacts iterations : USize)
  (params : @& FloatArray) (targets : @& FloatArray) : FloatArray × ByteArray

def kernelParams (beta gravity : Float) : FloatArray :=
  ⟨#[DT, ALPHA, beta, PENALTY_MAX, STICK_THRESHOLD, F_WIRE_QUANTUM, BOUND, gravity]⟩

/-- Island sleep (like Jolt's 0.5 s at 0.03 m/s): a cube is quiet while every point of it moves slower than
    SLEEP_SPEED; an island sleeps once all its cubes have been quiet SLEEP_TICKS ticks. -/
def SLEEP_SPEED : Float := 0.03
def SLEEP_TICKS : Nat := 32

@[extern "cube_sleep_gather"] opaque sleepGather (s : @& FloatArray) (records floor manifolds awake : @& ByteArray)
  (count : USize) : FloatArray × ByteArray × ByteArray × ByteArray
@[extern "cube_sleep_scatter"] opaque sleepScatter (s : FloatArray) (compact : @& FloatArray)
  (records floor manifolds awake : @& ByteArray) (count : USize) : FloatArray × ByteArray × ByteArray × ByteArray

/-- Which cubes the step solves: islands with a cube not yet quiet, then every island a candidate pair joins to
    one of those, until none does. -/
def awakeMask (w : World) (pairs island : Array Nat) : Array Bool := Id.run do
  let count := w.count
  let quiet := if w.quiet.size == count then w.quiet else Array.replicate count 0
  let mut islandAwake := Array.replicate (count + 1) false
  for i in [0:count] do
    if quiet[i]! < SLEEP_TICKS || w.forced[i]! then islandAwake := islandAwake.set! island[i]! true
  let mut changed := true
  while changed do
    changed := false
    for p in pairs do
      let ia := island[p / 65536]!
      let ib := island[p % 65536]!
      if islandAwake[ia]! != islandAwake[ib]! then
        islandAwake := (islandAwake.set! ia true).set! ib true
        changed := true
  return (Array.range count).map (fun i => islandAwake[island[i]!]!)

/-- Quiet ticks after the step: a solved cube counts up while slow, restarts when not; a sleeper keeps its count. -/
def updateQuiet (w : World) (awake : Array Bool) : Array Nat := Id.run do
  let mut quiet := if w.quiet.size == w.count then w.quiet else Array.replicate w.count 0
  for i in [0:w.count] do
    if awake[i]! then
      let o := i * BS
      let v := rd3 w.s (o + VELOCITY)
      let a := rd3 w.s (o + SPIN)
      let slow := v.dot v < SLEEP_SPEED * SLEEP_SPEED && a.dot a * (BOUND * BOUND) < SLEEP_SPEED * SLEEP_SPEED
      quiet := quiet.set! i (if slow && !w.forced[i]! then quiet[i]! + 1 else 0)
  return quiet

def stepAll (w : World) (ns : FloatArray) (pairs island : Array Nat) : World :=
  let count := w.count
  let (records, floorRanges, manifolds) := buildContacts ns w.records w.floorRanges w.manifolds pairs count.toUSize
    w.contacts.toUSize (contactParams w.margin w.penaltyMin w.gravity)
  let contacts := records.size / (CS * 4)
  let (s, records) := avbdSolve ns records count.toUSize contacts.toUSize w.iterations.toUSize
    (kernelParams w.beta w.gravity) w.targets
  { w with s, records, floorRanges, contacts, manifolds, island, contactsLastStep := contacts }

/-- The kernel step over the awake cubes only (sleepGather's compact world), written back by sleepScatter. -/
def stepAwake (w : World) (ns : FloatArray) (pairs island : Array Nat) (awake : Array Bool) : World := Id.run do
  let count := w.count
  let mask := ByteArray.mk (awake.map (fun b => if b then (1 : UInt8) else 0))
  let mut index := Array.replicate (count + 1) 0
  let mut next := 0
  for i in [0:count] do
    if awake[i]! then
      index := index.set! i next
      next := next + 1
  let compactPairs := (pairs.filter (fun p => awake[p / 65536]! && awake[p % 65536]!)).map
    (fun p => index[p / 65536]! * 65536 + index[p % 65536]!)
  let (cs, oldRecords, oldFloor, oldManifolds) := sleepGather ns w.records w.floorRanges w.manifolds mask count.toUSize
  let (records, floorRanges, manifolds) := buildContacts cs oldRecords oldFloor oldManifolds compactPairs
    next.toUSize (oldRecords.size / (CS * 4)).toUSize (contactParams w.margin w.penaltyMin w.gravity)
  let contacts := records.size / (CS * 4)
  let mut targets := FloatArray.empty
  if w.targets.size == count * TARGET then
    for i in [0:count] do
      if awake[i]! then
        for j in [0:TARGET] do targets := targets.push (w.targets.get! (i * TARGET + j))
  let (cs, records) := avbdSolve cs records next.toUSize contacts.toUSize w.iterations.toUSize
    (kernelParams w.beta w.gravity) targets
  let (s, records, floorRanges, manifolds) := sleepScatter ns cs records floorRanges manifolds mask count.toUSize
  return { w with s, records, floorRanges, contacts, manifolds, island, contactsLastStep := contacts }

def step (w : World) : World := Id.run do
  let count := w.count
  let bodyEnd := (count + 1) * BS
  let ns := floatPrefix w.s bodyEnd.toUSize bodyEnd.toUSize
  let (pairs, island) := broadphase ns count.toUSize (F_2_0 * BOUND + w.margin) ISLAND_REACH BOUND DT
  if w.kernel && w.sleep then
    let awake := awakeMask w pairs island
    let w := if awake.all id then stepAll w ns pairs island else stepAwake w ns pairs island awake
    return { w with quiet := updateQuiet w awake }
  let (records, floorRanges, manifolds) := buildContacts ns w.records w.floorRanges w.manifolds pairs count.toUSize
    w.contacts.toUSize (contactParams w.margin w.penaltyMin w.gravity)
  let contacts := records.size / (CS * 4)
  -- Jolt stops iterating once an iteration applies no impulse; here once no body moved a wire quantum (1 um).
  if w.kernel then
    -- The kernel runs the step's start and end itself; the request tail after the bodies is left for the next copy.
    let (s, records) := avbdSolve ns records count.toUSize contacts.toUSize w.iterations.toUSize
      (kernelParams w.beta w.gravity) w.targets
    return { w with s, records, floorRanges, contacts, manifolds, island, contactsLastStep := contacts }
  -- The oracle: the same iterations in Lean, on the records widened to doubles after the bodies.
  let mut s := appendRecords ns records
  s := forRange (beginStep w.gravity) 0 count s
  -- Driven cubes (the kernel's slot 31): the predicted pose is the inertial target and the first guess.
  if w.targets.size == count * TARGET then
    for i in [0:count] do
      if w.targets.get! (i * TARGET) != F_0_0 then
        let o := i * BS
        let t := rd3 w.targets (i * TARGET + 1)
        let inCell := t - rd3 s (o + CELL)
        let q := rdB w.targets (i * TARGET + 4)
        s := wrB (wr3 (wrB (wr3 s (o + INERTIAL) inCell) (o + INERTIAL_ROTATION) q) o inCell) (o + ROTATION) q
  -- Body-to-contact lists (Cloth.Avbd.AdjacencyKwise's CSR with K = 2); the kernel builds its own.
  let mut counts := Array.replicate (count + 2) 0
  for c in [0:contacts] do
    let o := bodyEnd + c * CS
    counts := counts.modify (toIndex (s.get! o)) (· + 1)
    counts := counts.modify (toIndex (s.get! (o + 1))) (· + 1)
  let mut offsets := Array.replicate (count + 2) 0
  for i in [0:count + 1] do
    offsets := offsets.set! (i + 1) (offsets[i]! + counts[i]!)
  let mut cursor := offsets
  let mut list := Array.replicate (offsets[count + 1]!) 0
  for c in [0:contacts] do
    let o := bodyEnd + c * CS
    let a := toIndex (s.get! o)
    let b := toIndex (s.get! (o + 1))
    list := list.set! cursor[a]! c
    cursor := cursor.modify a (· + 1)
    list := list.set! cursor[b]! c
    cursor := cursor.modify b (· + 1)
  for _ in [0:w.iterations] do
    let before := s
    s := forRange (primal bodyEnd offsets list) 0 count s
    s := forRange (dual w.beta bodyEnd) 0 contacts s
    if !movedAQuantum before s count then break
  s := forRange endStep 0 count s
  s := carryCells s count.toUSize
  let records := recordsOf s bodyEnd.toUSize (contacts * CS).toUSize
  return { w with s := floatPrefix s bodyEnd.toUSize bodyEnd.toUSize, records, floorRanges, contacts, manifolds, island, contactsLastStep := contacts }

/-! ## Ops and output -/

@[inline] def mix (hash bits : UInt64) : UInt64 :=
  let h := (hash ^^^ bits) * 0x100000001b3
  h ^^^ (h >>> 29)

@[extern "cube_digest"] opaque digestState (s : @& FloatArray) (count stride : USize) : UInt64

def digest (w : World) : UInt64 := digestState w.s w.count.toUSize BS.toUSize

/-- The world's speed of light (m/s), the one speed limit: no body moves, and no hand or throw drives one, faster
    than this; for a turn it bounds the corners' speed. A world constant we choose, not a tuning knob. -/
def LIGHT_SPEED : Float := 100.0

/-- A held cube is driven toward its hand no faster than HOLD_LEAD times the hand's own speed, and at least
    HOLD_MIN_SPEED (m/s). A hand that jumps without moving (the page's grab onto its drag plane, a lost push) is then
    followed, not thrown: driven at light speed, the cube swept its neighbours away at tens of m/s
    (hidama-netphysd#94, spike/drag-launch). -/
def HOLD_LEAD : Float := 1.25
def HOLD_MIN_SPEED : Float := 3.0

/-- The share of the angle between a held cube and its hand taken back in one tick, once the cube has turned with the
    hand's own turn since the last tick. A turning hand is followed without lag, and a knock that turns the cube
    decays over ticks instead of snapping back (resident_proof holdinsolver bounds the share at a half). -/
def HOLD_TURN_SHARE : Float := 0.4

/-- The pose a held cube is driven to this tick: the hand, reached no faster than the hand moves (HOLD_LEAD,
    HOLD_MIN_SPEED) or, with no hand speed, than light. Its rotation turns with the hand's turn since the last tick,
    then toward the hand along the geodesic by HOLD_TURN_SHARE of the angle left between them. The solve projects it out of contact (the driven body's inertial target, no gravity).
    TARGET per cube, empty when none is held. -/
def holdPoses (w : World) : FloatArray := Id.run do
  let mut out := FloatArray.mk (Array.replicate (w.count * TARGET) F_0_0)
  for i in [0:w.count] do
    if w.held[i]! then
      let speed := if w.handSpeed.size == w.count then
        min LIGHT_SPEED (max (HOLD_LEAD * w.handSpeed.get! i) HOLD_MIN_SPEED) else LIGHT_SPEED
      let reach := speed * DT
      let o := i * BS
      let s := w.s
      let here := rd3 s (o + CELL) + rd3 s o
      let d := rd3 w.hand (i * HAND) - here
      let len := (d.dot d).sqrt
      let p := if len > reach then here + d * (reach / len) else here + d
      let t := rdB w.hand (i * HAND + 3)
      let carried := if w.heldBefore.size == w.count && w.handBefore.size == w.count * HAND && w.heldBefore[i]! then
        Basis.rotationVector t (rdB w.handBefore (i * HAND + 3)) else V3.zero
      let q := (rdB s (o + ROTATION)).turn carried
      let e := Basis.rotationVector t q
      let angle := (e.dot e).sqrt
      let r := if angle * BOUND <= F_WIRE_QUANTUM then t else
        q.turn (e * (min (HOLD_TURN_SHARE * angle) (reach / BOUND) / angle))
      out := wrB (wr3 (out.set! (i * TARGET) F_1_0) (i * TARGET + 1) p) (i * TARGET + 4) r
  return out

/-- Driven cubes' velocities set to reach their targets this tick, so the broadphase's predictive reach covers the
    move (the solve itself ignores them for a driven body). -/
def seedDriven (w : World) : World := Id.run do
  if w.targets.size != w.count * TARGET then return w
  let mut s := w.s
  for i in [0:w.count] do
    if w.targets.get! (i * TARGET) != F_0_0 then
      let o := i * BS
      let tp := rd3 w.targets (i * TARGET + 1)
      let t := rdB w.targets (i * TARGET + 4)
      s := wr3 (wr3 s (o + VELOCITY) ((tp - rd3 s (o + CELL) - rd3 s o) * (F_1_0 / DT))) (o + SPIN)
        (Basis.rotationVector t (rdB s (o + ROTATION)) * (F_1_0 / DT))
  return { w with s }

/-- v capped at light speed, w so that the corners move no faster than light. -/
def lightCap (v : V3) (limit : Float) : V3 :=
  let len := (v.dot v).sqrt
  if len > limit then v * (limit / len) else v

@[inline] def readU32 (b : ByteArray) (o : Nat) : Nat :=
  -- In UInt32: a Nat shift goes through GMP.
  ((b.get! o).toUInt32 ||| ((b.get! (o + 1)).toUInt32 <<< 8) ||| ((b.get! (o + 2)).toUInt32 <<< 16)
    ||| ((b.get! (o + 3)).toUInt32 <<< 24)).toNat

@[inline] def readF64 (b : ByteArray) (o : Nat) : Float := Id.run do
  let mut bits : UInt64 := 0
  for k in [0:8] do
    bits := bits ||| ((b.get! (o + k)).toUInt64 <<< (8 * k).toUInt64)
  return Float.ofBits bits


/-- PLACE (op 5): body i takes the op's pose, position (world metres) then quaternion (the ABI's), at rest. The scene's data
    (a smart object's users) chooses every pose, so the engine holds no layout. -/
def place (w : World) (i : Nat) (input : ByteArray) (o : Nat) : World := Id.run do
  let b := i * BS
  let p : V3 := ⟨readF64 input (o + 8), readF64 input (o + 16), readF64 input (o + 24)⟩ - rd3 w.s (b + CELL)
  let q := (Basis.ofQuaternion (readF64 input (o + 32)) (readF64 input (o + 40)) (readF64 input (o + 48))
    (readF64 input (o + 56))).getD (rdB w.s (b + ROTATION))
  let mut s := w.s
  for copy in [0, START, INERTIAL] do
    s := wrB (wr3 s (b + copy) p) (b + copy + ROTATION) q
  for rate in [VELOCITY, SPIN, PREVIOUS_VELOCITY] do
    s := wr3 s (b + rate) V3.zero
  return { w with s }

/-- World.hand with body i's hand from a HOLD op: position (world metres) then quaternion, the ABI's. The hand is
    network input: a position that is not finite keeps the body's, a quaternion that is zero or not finite keeps the
    body's rotation, so one bad sample cannot make a pose non-finite. -/
def holdFromOp (w : World) (i : Nat) (input : ByteArray) (o : Nat) : FloatArray :=
  let b := i * BS
  let finite (x : Float) : Bool := !x.isNaN && !x.isInf
  let p : V3 := ⟨readF64 input (o + 8), readF64 input (o + 16), readF64 input (o + 24)⟩
  let p := if finite p.x && finite p.y && finite p.z then p else rd3 w.s (b + CELL) + rd3 w.s b
  let q := (Basis.ofQuaternion (readF64 input (o + 32)) (readF64 input (o + 40)) (readF64 input (o + 48))
    (readF64 input (o + 56))).getD (rdB w.s (b + ROTATION))
  wrB (wr3 w.hand (i * HAND) p) (i * HAND + 3) q

@[extern "cube_hold_targets"] opaque holdTargets (input : @& ByteArray) (count : USize) : FloatArray

/-- Applies the ops of one input buffer, steps once. A RESET returns the new world unstepped, after the PLACE ops
    that follow it in the same buffer. -/
def tick (w : World) (input : ByteArray) : World := Id.run do
  let mut w := { w with forced := Array.replicate w.count false, held := Array.replicate w.count false }
  -- netphysd's hold samples: the hand each tracked cube follows this tick, dead-reckoned between pushes.
  let targets := holdTargets input w.count.toUSize
  -- After the 8 per cube: each hand's speed (m/s), from its pushed velocity.
  if targets.size == w.count * (TARGET + 1) then
    w := { w with handSpeed := FloatArray.mk ((Array.range w.count).map (fun i => targets[w.count * TARGET + i]!)) }
  let mut tracked := false
  for i in [0:w.count] do
    if targets[i * TARGET]! == F_1_0 then
      let mut hand := w.hand
      for c in [0:HAND] do
        hand := hand.set! (i * HAND + c) targets[i * TARGET + 1 + c]!
      w := { w with hand, held := w.held.set! i true, forced := w.forced.set! i true }
      tracked := true
  let ops := if input.size >= 8 && readU32 input 0 == 0x3149504E then min (readU32 input 4) ((input.size - 8) / 64) else 0
  let mut fresh : Option World := none
  for k in [0:ops] do
    let o := 8 + k * 64
    let opcode := readU32 input o
    let gid := readU32 input (o + 4)
    if let some r := fresh then
      if opcode == 5 && gid >= 1 && gid <= r.count then fresh := some (place r (gid - 1) input o)
      continue
    if opcode == 2 then
      let c := readF64 input (o + 8)
      let count := if c >= F_1_0 then c.toUInt64.toNat else w.count
      fresh := some { reset count (readF64 input (o + 16)).toUInt64.toNat (readF64 input (o + 32)).toUInt64.toNat
        (readF64 input (o + 40)).toUInt64.toNat with sleep := w.sleep }
      continue
    if gid >= 1 && gid <= w.count then
      let i := gid - 1
      w := { w with forced := w.forced.set! i true }
      if opcode == 0 then
        w := { w with hand := holdFromOp w i input o, held := w.held.set! i true }
      else if opcode == 1 then
        let o2 := i * BS
        let mut s := w.s
        let v : V3 := ⟨readF64 input (o + 8), readF64 input (o + 16), readF64 input (o + 24)⟩
        let a : V3 := ⟨readF64 input (o + 32), readF64 input (o + 40), readF64 input (o + 48)⟩
        s := wr3 (wr3 s (o2 + VELOCITY) (lightCap v LIGHT_SPEED)) (o2 + SPIN) (lightCap a (LIGHT_SPEED / BOUND))
        w := { w with s }
  if let some r := fresh then return r
  -- Only an op holds a cube (held starts false each tick), so a tick without ops skips the scan.
  w := { w with targets := if (ops > 0 || tracked) && w.held.any id then holdPoses w else FloatArray.empty }
  w := { w with handBefore := w.hand, heldBefore := w.held }
  return step (seedDriven w)

@[inline] def pushU32 (b : ByteArray) (v : Nat) : ByteArray :=
  let v := v.toUInt32
  (((b.push v.toUInt8).push (v >>> 8).toUInt8).push (v >>> 16).toUInt8).push (v >>> 24).toUInt8

@[inline] def pushU64 (b : ByteArray) (v : UInt64) : ByteArray :=
  pushU32 (pushU32 b (v &&& 0xFFFFFFFF).toNat) (v >>> 32).toNat

@[extern "cube_emit_bodies"] opaque emitBodies (b : ByteArray) (s : @& FloatArray) (count stride : USize)
  (flags : @& Array UInt32) : ByteArray

def emit (w : World) (tickNumber : Nat) : ByteArray := Id.run do
  -- A sleeping island's cubes carry the asleep bit (1) and are not counted awake, so netphysd neither writes
  -- nor sends them, and an island with none awake goes silent.
  let quiet := if w.quiet.size == w.count then w.quiet else Array.replicate w.count 0
  let mut islandAwake := Array.replicate (w.count + 1) (!w.sleep)
  for i in [0:w.count] do
    if quiet[i]! < SLEEP_TICKS || w.forced[i]! then islandAwake := islandAwake.set! w.island[i]! true
  let mut flags : Array UInt32 := Array.emptyWithCapacity w.count
  let mut awake := 0
  for i in [0:w.count] do
    let isl : UInt32 := Nat.toUInt32 w.island[i]!
    let asleep := !islandAwake[w.island[i]!]!
    let bit : UInt32 := (if w.forced[i]! then 2 else 0) ||| (if asleep then 1 else 0)
    awake := if asleep then awake else awake + 1
    flags := flags.push (bit ||| (isl <<< (8 : UInt32)))
  let mut b := ByteArray.emptyWithCapacity (32 + 64 * w.count)
  b := pushU32 b 0x314F504E
  b := pushU32 b tickNumber
  b := pushU32 b w.count
  b := pushU32 b awake
  b := pushU64 b (digest w)
  b := pushU64 b w.contactsLastStep.toUInt64
  b := emitBodies b w.s w.count.toUSize BS.toUSize flags
  return b

end Cube

namespace Cube
/-- Body i's position less an origin given in micrometres, for the translation gate. -/
def relativePosition (s : FloatArray) (i : Nat) (originUm : Int × Int × Int) : V3 :=
  let o := i * BS
  let axis (k : Nat) (um : Int) : Float :=
    ((s.get! (o + CELL + k) - (um.fdiv 1000000).toFloat) + s.get! (o + k)) - (um.fmod 1000000).toFloat * F_MICROMETRE
  ⟨axis 0 originUm.1, axis 1 originUm.2.1, axis 2 originUm.2.2⟩

/-- Body i's absolute position, cell plus local (rounded to a double). -/
def position (s : FloatArray) (i : Nat) : V3 := rd3 s (i * BS + CELL) + rd3 s (i * BS)
end Cube
