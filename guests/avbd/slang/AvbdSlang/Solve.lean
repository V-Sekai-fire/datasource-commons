-- SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee
-- SPDX-License-Identifier: MIT
import LeanSlang

/-!
# The AVBD iterations of one cube tick, as one Slang kernel

The primal sweep over bodies and the dual sweep over contacts (Giles, avbd-demo3d), repeated until an
iteration moves no body a wire quantum, as Jolt stops once an iteration applies no impulse. One thread runs
the Gauss-Seidel sweeps in order, so the result is deterministic.

Slang has no double here, so the kernel works on deltas from the step start: `body` holds each body's
position change, rotation, step-start rotation, inertial target change and rotation, its mass and
moment over dt², and its rotation change since the step start (kept so each contact need not recompute it). The host keeps the absolute double positions and adds the deltas back.
A rotation is the 6D basis, its first two columns (the third is their cross product): an element of SO(3), never a
quaternion. A turn is the exponential map (Rodrigues on each column, then Gram–Schmidt) and a rotation change is the
logarithm map (`rotationVector`), so a free body keeps its spin exactly.

Buffers: `body` KB floats per body (the static floor last; layout at KB), `contact` the host's 46-float contact records,
`offsets`, `list` and `cursor` scratch for the body-to-contact CSR the kernel builds, `sizes` (bodies, contacts, iterations), `params` (alpha, beta,
penalty max, stick threshold, squared wire quantum, cube bound, dt, gravity). The kernel also runs the step's
start (inertial targets, warm start) and end (velocities).
-/

namespace AvbdSlang
open LeanSlang

abbrev E := SlangExpr
instance : Add E := ⟨.bin "+"⟩
instance : Sub E := ⟨.bin "-"⟩
instance : Mul E := ⟨.bin "*"⟩
instance : Div E := ⟨.bin "/"⟩
instance : Neg E := ⟨.un "-"⟩

def v (n : String) : E := .var n
/-- Index literals are int: RV64 sign-extends 32-bit results for free (addw), while uint indices cost a
    zero-extension (slli, srli) per address. -/
def u (n : Nat) : E := .var (toString n)
def f (x : Float) : E := .litFloat x
def call (n : String) (a : List E) : E := .call n a
def mem (e : E) (m : String) : E := .member e m
def lt (a b : E) : E := .bin "<" a b
def ge (a b : E) : E := .bin ">=" a b
def le (a b : E) : E := .bin "<=" a b
def gt (a b : E) : E := .bin ">" a b
def eq (a b : E) : E := .bin "==" a b
def andE (a b : E) : E := .bin "&&" a b
def orE (a b : E) : E := .bin "||" a b
def sel (c t e : E) : E := .ternary c t e

def F : SlangType := .scalar .float
def F3 : SlangType := .vec .float 3
def F4 : SlangType := .vec .float 4
def U : SlangType := .scalar .int

def body (i : E) : E := .index (v "body") i
def contact (i : E) : E := .index (v "contact") i
def param (k : Nat) : E := .index (v "params") (u k)
/-- A parameter, read once into a local at the kernel's start: the buffers may alias, so a load from `params` after
    any store would be repeated. -/
def pv (k : Nat) : E := v s!"p{k}"
def ld3 (buf : E → E) (o : E) : E := call "float3" [buf o, buf (o + u 1), buf (o + u 2)]
def ld4 (buf : E → E) (o : E) : E := call "float4" [buf o, buf (o + u 1), buf (o + u 2), buf (o + u 3)]
def st3 (buf : E → E) (o : E) (x : E) : List SlangStmt :=
  [.assign (buf o) (mem x "x"), .assign (buf (o + u 1)) (mem x "y"), .assign (buf (o + u 2)) (mem x "z")]
def st4 (buf : E → E) (o : E) (x : E) : List SlangStmt :=
  st3 buf o x ++ [.assign (buf (o + u 3)) (mem x "w")]
/-- A fused dot product: two roundings fewer than Slang's, the same result on every IEEE target. -/
def comp (e : E) (k : Nat) : E := mem e (match k with | 0 => "x" | 1 => "y" | _ => "z")

def dot (a b : E) : E :=
  call "fma" [mem a "z", mem b "z", call "fma" [mem a "y", mem b "y", mem a "x" * mem b "x"]]

def let1 (t : SlangType) (n : String) (e : E) : SlangStmt := .declInit t n e
def set (a b : E) : SlangStmt := .assign a b

/-- Quaternions are float4 (w, x, y, z) in components (x, y, z, w). -/
def qw (q : E) : E := mem q "x"
def qx (q : E) : E := mem q "y"
def qy (q : E) : E := mem q "z"
def qz (q : E) : E := mem q "w"

/-- The kernel's body record (floats): position change 0..2, rotation 3..8 (columns c0, c1), step-start rotation 9..14,
    inertial position change 15..17, inertial rotation 18..23, mass and moment over dt² 24 and 25, rotation change
    since the step start 26..28, velocity 29..31, spin 32..34, last step's vertical velocity 35, driven 36. -/
def KB : Nat := 37
def K_ROTATION : Nat := 3
def K_START_ROTATION : Nat := 9
def K_INERTIAL : Nat := 15
def K_INERTIAL_ROTATION : Nat := 18
def K_MASS : Nat := 24
def K_MOMENT : Nat := 25
def K_ROTATION_CHANGE : Nat := 26
def K_VELOCITY : Nat := 29
def K_SPIN : Nat := 32
def K_PREVIOUS_VERTICAL : Nat := 35
def K_DRIVEN : Nat := 36

/-- c turned about the unit axis k by the angle with this cosine and sine (Rodrigues). A zero axis leaves c. -/
def turnColumnFn : SlangFunctionDecl :=
  let c := v "c"; let k := v "k"
  { retType := F3, name := "turnColumn"
    params := [{ name := "c", type := F3 }, { name := "k", type := F3 }, { name := "cosine", type := F }, { name := "sine", type := F }]
    body := [.retExpr (c * v "cosine" + call "cross" [k, c] * v "sine" + k * (dot k c * (f 1.0 - v "cosine")))] }

/-- The rotation vector that turns basis b onto basis a, log(A Bᵀ): with A Bᵀ = Σ aₖ bₖᵀ, Σ bₖ × aₖ = 2 sin θ n and
    Σ aₖ · bₖ = 1 + 2 cos θ. Near a half turn the axis comes from the symmetric part, cos θ I + (1 - cos θ) n nᵀ. -/
def rotationVectorFn : SlangFunctionDecl :=
  let a0 := v "a0"; let a1 := v "a1"; let b0 := v "b0"; let b1 := v "b1"; let a2 := v "a2"; let b2 := v "b2"
  let column (m : String) (unit : E) : E :=
    (a0 * mem b0 m + a1 * mem b1 m + a2 * mem b2 m + b0 * mem a0 m + b1 * mem a1 m + b2 * mem a2 m) * f 0.5
      - unit * v "cosine"
  { retType := F3, name := "rotationVector"
    params := [{ name := "a0", type := F3 }, { name := "a1", type := F3 }, { name := "b0", type := F3 }, { name := "b1", type := F3 }]
    body :=
      [ let1 F3 "a2" (call "cross" [a0, a1]), let1 F3 "b2" (call "cross" [b0, b1])
      , let1 F3 "vee" (call "cross" [b0, a0] + call "cross" [b1, a1] + call "cross" [b2, a2])
      , let1 F "cosine" (f 0.5 * (dot a0 b0 + dot a1 b1 + dot a2 b2 - f 1.0))
      , let1 F "sine" (f 0.5 * call "sqrt" [dot (v "vee") (v "vee")])
      , .ifThen (andE (lt (v "sine") (f 0.000001)) (gt (v "cosine") (f 0.0))) [.retExpr (v "vee" * f 0.5)] []
      , let1 F "angle" (call "atan2" [v "sine", v "cosine"])
      , .ifThen (ge (v "sine") (f 0.000001)) [.retExpr (v "vee" * (v "angle" / (f 2.0 * v "sine")))] []
      , let1 F3 "diagonal" (a0 * b0 + a1 * b1 + a2 * b2)
      , let1 F3 "column" (sel (andE (ge (mem (v "diagonal") "x") (mem (v "diagonal") "y")) (ge (mem (v "diagonal") "x") (mem (v "diagonal") "z")))
          (column "x" (call "float3" [f 1.0, f 0.0, f 0.0]))
          (sel (ge (mem (v "diagonal") "y") (mem (v "diagonal") "z")) (column "y" (call "float3" [f 0.0, f 1.0, f 0.0]))
            (column "z" (call "float3" [f 0.0, f 0.0, f 1.0]))))
      , let1 F3 "axis" (v "column" * (f 1.0 / call "sqrt" [dot (v "column") (v "column")]))
      , .retExpr (v "axis" * sel (lt (dot (v "axis") (v "vee")) (f 0.0)) (-(v "angle")) (v "angle")) ] }

/-- `name`0 and `name`1, the basis (c0, c1) turned by the rotation vector d: Rodrigues on each column, then
    Gram–Schmidt (rotation-star's of6D) so rounding never leaves SO(3). -/
def turnBasis (name : String) (c0 c1 d : E) : List SlangStmt :=
  let angle := v s!"{name}_angle"
  let axis := v s!"{name}_axis"
  let t0 := v s!"{name}_t0"; let t1 := v s!"{name}_t1"; let r0 := v s!"{name}0"; let u1 := v s!"{name}_u1"
  [ let1 F s!"{name}_angle" (call "sqrt" [dot d d])
  -- LeanSlang prints six decimals, so a tiny guard literal would read 0: a zero turn takes a zero axis instead.
  , let1 F3 s!"{name}_axis" (d * sel (gt angle (f 0.0)) (f 1.0 / angle) (f 0.0))
  , let1 F s!"{name}_cosine" (call "cos" [angle]), let1 F s!"{name}_sine" (call "sin" [angle])
  , let1 F3 s!"{name}_t0" (call "turnColumn" [c0, axis, v s!"{name}_cosine", v s!"{name}_sine"])
  , let1 F3 s!"{name}_t1" (call "turnColumn" [c1, axis, v s!"{name}_cosine", v s!"{name}_sine"])
  , let1 F3 s!"{name}0" (t0 * (f 1.0 / call "sqrt" [dot t0 t0]))
  , let1 F3 s!"{name}_u1" (t1 - r0 * dot r0 t1)
  , let1 F3 s!"{name}1" (u1 * (f 1.0 / call "sqrt" [dot u1 u1])) ]

/-- A counted loop whose index is an int: LeanSlang's loop variable is a uint, and a uint index costs a
    zero-extension (slli, srli) per address on RV64. -/
def forI (name : String) (lo hi : E) (body : List SlangStmt) : SlangStmt :=
  .forCount s!"{name}_u" lo hi (let1 U name (call "int" [v s!"{name}_u"]) :: body)

/-- One contact's constraint value cv (Taylor form about the step start) and clamped force fr, with its friction
    scale and bound, for the record at `co`. Inlined into both sweeps, so the basis (cn, ct1, ct2), the angular
    Jacobian rows (ja0..2, jb0..2) and the penalty (pen) it loads serve the primal stamp too. -/
def cache (i : E) : E := .index (v "cvc") i

/-- The floor basis's component (row r, axis k): 0 for a zero, else its sign (see `basis`). A floor record's angular rows,
    rBw × axis, are exactly zero along that axis (the contact kernel writes the zero). -/
def floorBasis (r k : Nat) : Int :=
  match r, k with
  | 0, 1 => -1 | 1, 2 => -1 | 2, 0 => 1 | _, _ => 0

/-- A dot product without the term of axis `skip` (exactly zero on the floor), else the same fused sum. -/
def dotSkip (skip : Nat) (a b : E) : E :=
  let t (k : Nat) := (comp a k, comp b k)
  let ts := (List.range 3).filter (· != skip)
  match ts with
  | [i, j] => call "fma" [(t j).1, (t j).2, (t i).1 * (t i).2]
  | _ => dot a b

/-- The axis of the floor basis's row r. -/
def floorAxis (r : Nat) : Nat := match r with | 0 => 1 | 1 => 2 | _ => 0

/-- Row r of the floor basis dotted with x: its axis's component, signed. -/
def floorDot (r : Nat) (x : E) : E :=
  if floorBasis r (floorAxis r) == 1 then comp x (floorAxis r) else -(comp x (floorAxis r))

/-- The constraint value cv of the record at `co` from the body deltas (Taylor form about the step start). -/
def evaluateCv (floor : Bool) : List SlangStmt :=
  let co := v "contact_offset"
  let row (j : E) (ja jb : String) (c0 : E) : E :=
    c0 * (f 1.0 - pv 0) + dot j (v "dla") + dot (v ja) (v "daa") - dot j (v "dlb") - dot (v jb) (v "dab")
  -- Floor rows: the basis row is a signed axis, the angular row zero along it.
  let rowB (r : Nat) (jb : String) (c0 : E) : E :=
    c0 * (f 1.0 - pv 0) - floorDot r (v "dlb") - dotSkip (floorAxis r) (v jb) (v "dab")
  [ let1 F3 "jb0" (ld3 contact (co + u 37)), let1 F3 "jb1" (ld3 contact (co + u 40)), let1 F3 "jb2" (ld3 contact (co + u 43))
  , let1 F3 "dlb" (ld3 body (v "offset_b"))
  , let1 F3 "dab" (ld3 body (v "offset_b" + u K_ROTATION_CHANGE))
  , let1 F3 "c0" (ld3 contact (co + u 17)) ] ++
  -- A on the floor (static, its deltas zero) adds nothing: skip its terms and loads.
  (if floor then
    [ set (v "constraint_value") (call "float3"
        [ rowB 0 "jb0" (mem (v "c0") "x"), rowB 1 "jb1" (mem (v "c0") "y")
        , rowB 2 "jb2" (mem (v "c0") "z") ]) ]
  else
    [ let1 F3 "ja0" (ld3 contact (co + u 28)), let1 F3 "ja1" (ld3 contact (co + u 31)), let1 F3 "ja2" (ld3 contact (co + u 34))
    , let1 F3 "dla" (ld3 body (v "offset_a"))
    , let1 F3 "daa" (ld3 body (v "offset_a" + u K_ROTATION_CHANGE))
    , set (v "constraint_value") (call "float3"
        [ row (v "cn") "ja0" "jb0" (mem (v "c0") "x")
        , row (v "ct1") "ja1" "jb1" (mem (v "c0") "y")
        , row (v "ct2") "ja2" "jb2" (mem (v "c0") "z") ]) ])

/-- The floor contacts' basis as the contact kernel writes it: n (0, -1, 0), t1 (0, -0, -1), t2 (1, 0, 0). Constants in
    place of loads give the same values, and the products by one fold away. -/
def basis (floor : Bool) (co : E) : List SlangStmt :=
  if floor then
    [ let1 F3 "cn" (call "float3" [f 0.0, f (-1.0), f 0.0]), let1 F3 "ct1" (call "float3" [f 0.0, -(f 0.0), f (-1.0)])
    , let1 F3 "ct2" (call "float3" [f 1.0, f 0.0, f 0.0]) ]
  else
    [ let1 F3 "cn" (ld3 contact (co + u 2)), let1 F3 "ct1" (ld3 contact (co + u 5)), let1 F3 "ct2" (ld3 contact (co + u 8)) ]

/-- The record's ends and Jacobian rows, which the force and the primal stamp share. -/
def evaluateHead (floor : Bool) : List SlangStmt :=
  let co := v "contact_offset"
  [ let1 U "offset_a" (if floor then v "body_count" * u KB else call "int" [contact co] * u KB)
  , let1 U "offset_b" (call "int" [contact (co + u 1)] * u KB) ]
  ++ basis floor co ++ [ let1 F3 "constraint_value" (f 0.0) ]

/-- The clamped force fr of the record at `co` from cv, with its friction scale and bound. -/
def evaluateForce : List SlangStmt :=
  let co := v "contact_offset"
  [ let1 F3 "penalty" (ld3 contact (co + u 20))
  , let1 F3 "l" (ld3 contact (co + u 23))
  , let1 F "normal_force" (call "min" [mem (v "penalty") "x" * mem (v "constraint_value") "x" + mem (v "l") "x", f 0.0])
  , let1 F "friction_1" (mem (v "penalty") "y" * mem (v "constraint_value") "y" + mem (v "l") "y")
  , let1 F "friction_2" (mem (v "penalty") "z" * mem (v "constraint_value") "z" + mem (v "l") "z")
  , let1 F "bound" (call "abs" [v "normal_force"] * contact (co + u 27))
  , let1 F "scale" (call "sqrt" [v "friction_1" * v "friction_1" + v "friction_2" * v "friction_2"])
  , .ifThen (andE (gt (v "scale") (v "bound")) (gt (v "scale") (f 0.0)))
      [ set (v "friction_1") (v "friction_1" * (v "bound" / v "scale")), set (v "friction_2") (v "friction_2" * (v "bound" / v "scale")) ] []
  , let1 F3 "force" (call "float3" [v "normal_force", v "friction_1", v "friction_2"]) ]

/-- One contact's constraint value cv and clamped force fr, with its friction scale and bound. -/
def evaluate (floor : Bool) : List SlangStmt := evaluateHead floor ++ evaluateCv floor ++ evaluateForce

/-- The 6x6 system's entries: lower triangles of the linear (l) and angular (a) blocks, the angular-by-linear
    block (c), as the Lean engine and the demo keep them. -/
def entries : List String :=
  ["l00", "l10", "l11", "l20", "l21", "l22", "a00", "a10", "a11", "a20", "a21", "a22",
   "c00", "c01", "c02", "c10", "c11", "c12", "c20", "c21", "c22"]


/-- Stamps one row (linear Jacobian jl, angular ja, stiffness k, force fr) into the system. -/
def stamp (jl ja k fr : E) : List SlangStmt :=
  -- Fused (one rounding, the same on every IEEE target): the accumulation is most of the primal's work.
  let acc (n : String) (x : E) : SlangStmt := set (v n) (call "fma" [k, x, v n])
  [ acc "l00" (comp jl 0 * comp jl 0), acc "l10" (comp jl 1 * comp jl 0), acc "l11" (comp jl 1 * comp jl 1)
  , acc "l20" (comp jl 2 * comp jl 0), acc "l21" (comp jl 2 * comp jl 1), acc "l22" (comp jl 2 * comp jl 2)
  , acc "a00" (comp ja 0 * comp ja 0), acc "a10" (comp ja 1 * comp ja 0), acc "a11" (comp ja 1 * comp ja 1)
  , acc "a20" (comp ja 2 * comp ja 0), acc "a21" (comp ja 2 * comp ja 1), acc "a22" (comp ja 2 * comp ja 2)
  , acc "c00" (comp ja 0 * comp jl 0), acc "c01" (comp ja 0 * comp jl 1), acc "c02" (comp ja 0 * comp jl 2)
  , acc "c10" (comp ja 1 * comp jl 0), acc "c11" (comp ja 1 * comp jl 1), acc "c12" (comp ja 1 * comp jl 2)
  , acc "c20" (comp ja 2 * comp jl 0), acc "c21" (comp ja 2 * comp jl 1), acc "c22" (comp ja 2 * comp jl 2)
  , set (v "rhs_linear") (call "fma" [jl, call "float3" [fr, fr, fr], v "rhs_linear"])
  , set (v "rhs_angular") (call "fma" [ja, call "float3" [fr, fr, fr], v "rhs_angular"]) ]

/-- The demo's LDL^T solve of the 6x6 system for -(bl, ba), into xl and xa. -/
def solve : List SlangStmt :=
  let s (n : String) (e : E) := let1 F n e
  let A (n : String) := v n
  [ s "L21" (A "l10" / A "l00"), s "L31" (A "l20" / A "l00"), s "L41" (A "c00" / A "l00")
  , s "L51" (A "c10" / A "l00"), s "L61" (A "c20" / A "l00"), s "D1" (A "l00")
  , s "D2" (A "l11" - v "L21" * v "L21" * v "D1")
  , s "L32" ((A "l21" - v "L21" * v "L31" * v "D1") / v "D2")
  , s "L42" ((A "c01" - v "L21" * v "L41" * v "D1") / v "D2")
  , s "L52" ((A "c11" - v "L21" * v "L51" * v "D1") / v "D2")
  , s "L62" ((A "c21" - v "L21" * v "L61" * v "D1") / v "D2")
  , s "D3" (A "l22" - (v "L31" * v "L31" * v "D1" + v "L32" * v "L32" * v "D2"))
  , s "L43" ((A "c02" - v "L31" * v "L41" * v "D1" - v "L32" * v "L42" * v "D2") / v "D3")
  , s "L53" ((A "c12" - v "L31" * v "L51" * v "D1" - v "L32" * v "L52" * v "D2") / v "D3")
  , s "L63" ((A "c22" - v "L31" * v "L61" * v "D1" - v "L32" * v "L62" * v "D2") / v "D3")
  , s "D4" (A "a00" - (v "L41" * v "L41" * v "D1" + v "L42" * v "L42" * v "D2" + v "L43" * v "L43" * v "D3"))
  , s "L54" ((A "a10" - v "L41" * v "L51" * v "D1" - v "L42" * v "L52" * v "D2" - v "L43" * v "L53" * v "D3") / v "D4")
  , s "L64" ((A "a20" - v "L41" * v "L61" * v "D1" - v "L42" * v "L62" * v "D2" - v "L43" * v "L63" * v "D3") / v "D4")
  , s "D5" (A "a11" - (v "L51" * v "L51" * v "D1" + v "L52" * v "L52" * v "D2" + v "L53" * v "L53" * v "D3"
      + v "L54" * v "L54" * v "D4"))
  , s "L65" ((A "a21" - v "L51" * v "L61" * v "D1" - v "L52" * v "L62" * v "D2" - v "L53" * v "L63" * v "D3"
      - v "L54" * v "L64" * v "D4") / v "D5")
  , s "D6" (A "a22" - (v "L61" * v "L61" * v "D1" + v "L62" * v "L62" * v "D2" + v "L63" * v "L63" * v "D3"
      + v "L64" * v "L64" * v "D4" + v "L65" * v "L65" * v "D5"))
  , s "y1" (-(mem (v "rhs_linear") "x"))
  , s "y2" (-(mem (v "rhs_linear") "y") - v "L21" * v "y1")
  , s "y3" (-(mem (v "rhs_linear") "z") - v "L31" * v "y1" - v "L32" * v "y2")
  , s "y4" (-(mem (v "rhs_angular") "x") - v "L41" * v "y1" - v "L42" * v "y2" - v "L43" * v "y3")
  , s "y5" (-(mem (v "rhs_angular") "y") - v "L51" * v "y1" - v "L52" * v "y2" - v "L53" * v "y3" - v "L54" * v "y4")
  , s "y6" (-(mem (v "rhs_angular") "z") - v "L61" * v "y1" - v "L62" * v "y2" - v "L63" * v "y3" - v "L64" * v "y4"
      - v "L65" * v "y5")
  , s "xa2" (v "y6" / v "D6")
  , s "xa1" (v "y5" / v "D5" - v "L65" * v "xa2")
  , s "xa0" (v "y4" / v "D4" - v "L54" * v "xa1" - v "L64" * v "xa2")
  , s "xl2" (v "y3" / v "D3" - v "L43" * v "xa0" - v "L53" * v "xa1" - v "L63" * v "xa2")
  , s "xl1" (v "y2" / v "D2" - v "L32" * v "xl2" - v "L42" * v "xa0" - v "L52" * v "xa1" - v "L62" * v "xa2")
  , s "xl0" (v "y1" / v "D1" - v "L21" * v "xl1" - v "L31" * v "xl2" - v "L41" * v "xa0" - v "L51" * v "xa1"
      - v "L61" * v "xa2") ]

def scratch (i : E) : E := .index (v "kf") i

/-- The stamping statements for entries `names` (see `stampPass`), from kk (stiffness), ff (signed force), the linear
    rows cn, ct1, ct2 and the side's angular rows g0..g2 in scope. -/
def stampEntries (floor : Bool) (names : List String) (grad : Option String) : List SlangStmt :=
  let digit (c : Char) : Nat := c.toNat - '0'.toNat
  let rowsL := ["cn", "ct1", "ct2"]
  let jac (ang : Bool) (r : Nat) : E := if ang then v s!"g{r}" else v (rowsL.getD r "cn")
  let entry (n : String) : SlangStmt :=
    let p := digit (n.get ⟨1⟩)
    let q := digit (n.get ⟨2⟩)
    -- The block letter picks the rows: l linear by linear, a angular by angular, c angular by linear.
    let (au, aw) := if n.startsWith "l" then (false, false) else if n.startsWith "a" then (true, true) else (true, false)
    -- The row scaled by its stiffness first (kl, ka): one product per row and side, not one per entry.
    let scaled (ang : Bool) (r : Nat) : E := v s!"{if ang then "ka" else "kl"}{r}"
    -- On the floor a linear row is a signed unit axis: a product by its zero adds nothing (a signed zero to a
    -- nonzero sum) and a product by its one is a plain sum, so only those terms remain.
    let term (acc : E) (r : Nat) : E :=
      if !floor then call "fma" [comp (scaled au r) p, comp (jac aw r) q, acc]
      -- The angular row (and so its scaled form) is zero along the row's axis.
      else if au && floorBasis r p != 0 then acc
      else if aw then (if floorBasis r q != 0 then acc else call "fma" [comp (scaled au r) p, comp (jac aw r) q, acc])
      else if au then
        (match floorBasis r q with
         | 0 => acc | 1 => acc + comp (scaled true r) p | _ => acc - comp (scaled true r) p)
      else if floorBasis r p == 0 || floorBasis r q == 0 then acc else acc + comp (v "kk") r
    set (v n) ((List.range 3).foldl term (v n))
  let gradStmts : List SlangStmt := match grad with
    | some g =>
      if floor && g == "rhs_linear" then
        -- Per component, the force of each row whose unit axis it is, with that axis's sign.
        let compSum (k : Nat) : E := (List.range 3).foldl (fun acc r =>
          match floorBasis r k with
          | 0 => acc | 1 => acc + comp (v "ff") r | _ => acc - comp (v "ff") r) (comp (v g) k)
        [set (v g) (call "float3" [compSum 0, compSum 1, compSum 2])]
      else if floor then
        let compSum (k : Nat) : E := (List.range 3).foldl (fun acc r =>
          if floorBasis r k != 0 then acc else call "fma" [comp (jac true r) k, comp (v "ff") r, acc]) (comp (v g) k)
        [set (v g) (call "float3" [compSum 0, compSum 1, compSum 2])]
      else [set (v g) ((List.range 3).foldl (fun acc r =>
        call "fma" [jac (g == "rhs_angular") r, call "float3" [comp (v "ff") r, comp (v "ff") r, comp (v "ff") r], acc]) (v g))]
    | none => []
  let needL := names.any (fun n => n.startsWith "l")
  let needA := names.any (fun n => n.startsWith "a" || n.startsWith "c")
  let scale (ang : Bool) : List SlangStmt := (List.range 3).map fun r =>
    let1 F3 s!"{if ang then "ka" else "kl"}{r}" (jac ang r * comp (v "kk") r)
  (if needL && !floor then scale false else []) ++ (if needA then scale true else []) ++ names.map entry ++ gradStmts

/-- One stamping pass over body i's contacts: entry "xPQ" takes k * u_P * w_Q for each row, with u, w the row's linear
    or angular Jacobian by the block letter x; `grad` also takes the row's Jacobian times its force. -/
def stampPass (floor : Bool) (lo hi : E) (names : List String) (grad : Option String) : SlangStmt :=
  let digit (c : Char) : Nat := c.toNat - '0'.toNat
  let rowsL := ["cn", "ct1", "ct2"]
  let jac (ang : Bool) (r : Nat) : E := if ang then v s!"g{r}" else v (rowsL.getD r "cn")
  let needAng := names.any (fun n => n.startsWith "a" || n.startsWith "c")
  let loads : List SlangStmt :=
    [ let1 U "contact_offset" (call "int" [.index (v "list") (v "k")] * u 46)
    , let1 F3 "kk" (ld3 scratch (v "k" * u 6))
    , let1 F3 "ff" (ld3 scratch (v "k" * u 6 + u 3)) ]
    ++ (if needAng then
         [ let1 U "jo" (if floor then u 37 else sel (eq (call "int" [contact (v "contact_offset")]) (v "i")) (u 28) (u 37))
         , let1 F3 "g0" (ld3 contact (v "contact_offset" + v "jo")), let1 F3 "g1" (ld3 contact (v "contact_offset" + v "jo" + u 3))
         , let1 F3 "g2" (ld3 contact (v "contact_offset" + v "jo" + u 6)) ] else [])
    ++ (if names.any (fun n => n.startsWith "l" || n.startsWith "c") || grad == some "rhs_linear" then
         basis floor (v "contact_offset") else [])
  forI "k" lo hi (loads ++ stampEntries floor names grad)

def pass2Entries : List String :=
  ["a00", "a10", "a11", "a20", "a21", "a22", "c00", "c01", "c02", "c10", "c11", "c12", "c20", "c21", "c22"]

def colourOf (i : E) : E := call "int" [.index (v "colour") i]
def cheb (i : E) : E := .index (v "cheb") i

/-- Pass 1 over body i's list entries lo..hi: each contact's force, its stiffness and signed force to the scratch `kf`
    (one slot per list entry), and the linear block. On a floor contact body i is side B. -/
def pass1 (floor : Bool) (lo hi : E) : SlangStmt :=
  forI "k" lo hi (
    [ let1 U "ci" (call "int" [.index (v "list") (v "k")])
    , let1 U "contact_offset" (v "ci" * u 46) ] ++ evaluateHead floor ++
    [ let1 Bool' "isA" (if floor then .var "false" else eq (call "int" [contact (v "contact_offset")]) (v "i"))
    , let1 F "sg" (sel (v "isA") (f 1.0) (f (-1.0)))
    -- Past the first sweep, cv is the dual's own when neither end moved since: the other end is static or not
    -- yet updated in this sweep (the same operations on the same values, so exact).
    , let1 U "other" (sel (v "isA") (call "int" [contact (v "contact_offset" + u 1)]) (call "int" [contact (v "contact_offset")]))
    -- Bodies sweep colour by colour (block colours; all 0 = the plain index order), so the other end is not yet
    -- updated when its colour is later, or it shares the colour (then its block) and a later index.
    -- A backward sweep (symmetric Gauss-Seidel) follows a forward one, so every cached value is stale there.
    , .ifThen (andE (andE (gt (v "it") (u 0)) (eq (v "backward") (u 0))) (if floor then .var "true" else
        orE (gt (colourOf (v "other")) (colourOf (v "i")))
          (andE (eq (colourOf (v "other")) (colourOf (v "i"))) (gt (v "other") (v "i")))))
        [set (v "constraint_value") (ld3 cache (v "ci" * u 3))] (evaluateCv floor) ] ++ evaluateForce
    ++ st3 scratch (v "k" * u 6) (v "penalty") ++ st3 scratch (v "k" * u 6 + u 3) (v "force" * v "sg")
    ++ [let1 F3 "kk" (v "penalty"), let1 F3 "ff" (v "force" * v "sg")]
    ++ stampEntries floor ["l00", "l10", "l11", "l20", "l21", "l22"] (some "rhs_linear"))
where Bool' : SlangType := .scalar .bool

/-- The primal update of body i (Eqs. 4-6). -/
def primal : List SlangStmt :=
  let o := v "o"
  let diag (n : String) : Bool := n == "l00" || n == "l11" || n == "l22" || n == "a00" || n == "a11" || n == "a22"
  [ let1 U "o" (v "i" * u KB)
  , let1 F3 "position_delta" (ld3 body o)
  , let1 F3 "q0" (ld3 body (o + u K_ROTATION)), let1 F3 "q1" (ld3 body (o + u (K_ROTATION + 3)))
  , let1 F "mass_over_dt2" (body (o + u K_MASS))
  , let1 F "moment_over_dt2" (body (o + u K_MOMENT)) ]
  ++ entries.map (fun n => let1 F n (if diag n then v (if n.startsWith "l" then "mass_over_dt2" else "moment_over_dt2") else f 0.0))
  ++ [ let1 F3 "rhs_linear" ((v "position_delta" - ld3 body (o + u K_INERTIAL)) * v "mass_over_dt2")
     , let1 U "list_start" (call "int" [.index (v "offsets") (v "i")])
     , let1 U "list_end" (call "int" [.index (v "offsets") (v "i" + u 1)])
     , let1 F3 "rhs_angular" (call "rotationVector" [v "q0", v "q1", ld3 body (o + u K_INERTIAL_ROTATION),
         ld3 body (o + u (K_INERTIAL_ROTATION + 3))] * v "moment_over_dt2")
     -- The body's floor contacts end its list (the floor pass's records come last): from kf on.
     , let1 U "floor_boundary" (v "list_end")
     , .whileLoop (andE (gt (v "floor_boundary") (v "list_start")) (ge (call "int" [.index (v "list") (v "floor_boundary" - u 1)]) (v "first_floor_contact")))
         [set (v "floor_boundary") (v "floor_boundary" - u 1)]
     -- Pass 1: each contact's force; its stiffness and signed force go to the scratch `kf` (one slot per list entry).
     , pass1 false (v "list_start") (v "floor_boundary"), pass1 true (v "floor_boundary") (v "list_end")
     -- Pass 1 also stamps the linear block; pass 2 the angular and coupling blocks, so neither holds all 27 sums
     -- (they spilled). Every sum takes the same fused operations in the same contact and row order as one pass;
     -- the side's sign rides on the force (exact: it cancels in the Hessian, and a sign flip commutes with the
     -- fused product). Four passes, one per block, reload too much; both gradients in pass 1 spill again.
     , stampPass false (v "list_start") (v "floor_boundary") pass2Entries (some "rhs_angular")
     , stampPass true (v "floor_boundary") (v "list_end") pass2Entries (some "rhs_angular")
     -- Dormant position weld (ball joint) to a parent body; weld[i*8] = parent (-1 = none), [+1..3] step-start
     -- residual, [+4..6] AL multiplier, [+7] penalty. Guarded, so a body with no weld is byte-identical.
     , let1 U "weld_parent" (call "int" [.index (v "weld") (v "i" * u 8)])
     , .ifThen (ge (v "weld_parent") (u 0))
         ([ let1 F3 "weld_constraint" (ld3 (fun k => .index (v "weld") k) (v "i" * u 8 + u 1) + v "position_delta" - ld3 body (v "weld_parent" * u KB))
          , let1 F "weld_stiffness" (.index (v "weld") (v "i" * u 8 + u 7))
          , let1 F3 "weld_force" (v "weld_stiffness" * v "weld_constraint" + ld3 (fun k => .index (v "weld") k) (v "i" * u 8 + u 4))
          , set (v "l00") (v "l00" + v "weld_stiffness"), set (v "l11") (v "l11" + v "weld_stiffness"), set (v "l22") (v "l22" + v "weld_stiffness")
          , set (v "rhs_linear") (v "rhs_linear" + v "weld_force") ]
          ++ st3 (fun k => .index (v "weld") k) (v "i" * u 8 + u 4) (v "weld_force")
          ++ [ set (.index (v "weld") (v "i" * u 8 + u 7))
                 (call "min" [v "weld_stiffness" + pv 1 * call "max" [call "abs" [mem (v "weld_constraint") "x"],
                    call "max" [call "abs" [mem (v "weld_constraint") "y"], call "abs" [mem (v "weld_constraint") "z"]]], pv 2]) ]) []
     ] ++ solve ++
     [ let1 F3 "solved_position" (call "float3" [v "xl0", v "xl1", v "xl2"])
     , let1 F3 "solved_rotation" (call "float3" [v "xa0", v "xa1", v "xa2"]) ]
     ++ st3 body o (v "position_delta" + v "solved_position")
     ++ turnBasis "rotation_new" (v "q0") (v "q1") (v "solved_rotation")
     ++ st3 body (o + u K_ROTATION) (v "rotation_new0") ++ st3 body (o + u (K_ROTATION + 3)) (v "rotation_new1")
     ++ [let1 F3 "rotation_delta" (call "rotationVector" [v "rotation_new0", v "rotation_new1",
           ld3 body (o + u K_START_ROTATION), ld3 body (o + u (K_START_ROTATION + 3))])]
     ++ st3 body (o + u K_ROTATION_CHANGE) (v "rotation_delta")
     ++ [ .ifThen (orE (ge (dot (v "solved_position") (v "solved_position")) (pv 4))
                       (ge (dot (v "solved_rotation") (v "solved_rotation") * pv 5 * pv 5) (pv 4)))
            [set (v "moved") (u 1)] [] ]
where Bool' : SlangType := .scalar .bool

/-- The dual update of contact c (Eqs. 11, 16). -/
def dual (floor : Bool) : List SlangStmt :=
  let co := v "contact_offset"
  [ let1 U "contact_offset" (v "c" * u 46) ] ++ evaluate floor
  ++ st3 cache (v "c" * u 3) (v "constraint_value")
  ++ st3 contact (co + u 23) (v "force")
  ++ [ .ifThen (lt (mem (v "force") "x") (f 0.0))
        [set (contact (co + u 20)) (call "min" [contact (co + u 20) + pv 1 * call "abs" [mem (v "constraint_value") "x"], pv 2])] []
     , .ifThen (le (v "scale") (v "bound"))
        [ set (contact (co + u 21)) (call "min" [contact (co + u 21) + pv 1 * call "abs" [mem (v "constraint_value") "y"], pv 2])
        , set (contact (co + u 22)) (call "min" [contact (co + u 22) + pv 1 * call "abs" [mem (v "constraint_value") "z"], pv 2])
        , set (contact (co + u 26)) (sel (lt (call "sqrt" [mem (v "constraint_value") "y" * mem (v "constraint_value") "y"
            + mem (v "constraint_value") "z" * mem (v "constraint_value") "z"]) (pv 3)) (f 1.0) (f 0.0)) ] [] ]

/-- The body-to-contact lists (Cloth.Avbd.AdjacencyKwise's CSR with K = 2) by counting sort, in contact order. -/
def csr : List SlangStmt :=
  let off (i : E) : E := .index (v "offsets") i
  let cur (i : E) : E := .index (v "cursor") i
  let bodies := v "body_count"
  let ends (c : E) : List SlangStmt :=
    [ let1 U "ca" (call "int" [contact (c * u 46)]), let1 U "cb" (call "int" [contact (c * u 46 + u 1)]) ]
  [ forI "i" (u 0) (bodies + u 2) [set (off (v "i")) (u 0)]
  , forI "c" (u 0) (v "contact_count") (ends (v "c") ++
      [ set (off (v "ca" + u 1)) (off (v "ca" + u 1) + u 1), set (off (v "cb" + u 1)) (off (v "cb" + u 1) + u 1) ])
  , forI "i" (u 0) (bodies + u 1) [set (off (v "i" + u 1)) (off (v "i" + u 1) + off (v "i"))]
  , forI "i" (u 0) (bodies + u 2) [set (cur (v "i")) (off (v "i"))]
  , forI "c" (u 0) (v "contact_count") (ends (v "c") ++
      [ set (.index (v "list") (cur (v "ca"))) (v "c"), set (cur (v "ca")) (cur (v "ca") + u 1)
      , set (.index (v "list") (cur (v "cb"))) (v "c"), set (cur (v "cb")) (cur (v "cb") + u 1) ]) ]

/-- The step start of body i (Eq. 2 and the adaptive warm start): the inertial target, the step-start pose, and the
    first guess, all as changes from the step start. A driven body (slot 31 set) keeps the target the host wrote in
    11..17, its predicted pose, and starts from it. -/
def beginStep : List SlangStmt :=
  let o := v "o"
  let dt := pv 6
  [ let1 U "o" (v "i" * u KB)
  , let1 F3 "q0" (ld3 body (o + u K_ROTATION)), let1 F3 "q1" (ld3 body (o + u (K_ROTATION + 3)))
  , let1 F3 "linear_velocity" (ld3 body (o + u K_VELOCITY))
  , let1 F3 "angular_velocity" (ld3 body (o + u K_SPIN))
  , let1 F "accel" ((mem (v "linear_velocity") "y" - body (o + u K_PREVIOUS_VERTICAL)) / dt)
  , let1 F "weight" (call "max" [f 0.0, call "min" [f 1.0, -(v "accel") / call "abs" [pv 7]]])
  , set (v "weight") (sel (eq (v "weight") (v "weight")) (v "weight") (f 0.0))
  , let1 F3 "gravity_vector" (call "float3" [f 0.0, pv 7, f 0.0]) ]
  ++ st3 body (o + u K_START_ROTATION) (v "q0") ++ st3 body (o + u (K_START_ROTATION + 3)) (v "q1")
  ++ [ .ifThen (eq (body (o + u K_DRIVEN)) (f 0.0))
        (st3 body (o + u K_INERTIAL) (v "linear_velocity" * dt + v "gravity_vector" * (dt * dt))
          ++ turnBasis "rotation_predicted" (v "q0") (v "q1") (v "angular_velocity" * dt)
          ++ st3 body (o + u K_INERTIAL_ROTATION) (v "rotation_predicted0")
          ++ st3 body (o + u (K_INERTIAL_ROTATION + 3)) (v "rotation_predicted1")
          ++ st3 body o (v "linear_velocity" * dt + v "gravity_vector" * (v "weight" * dt * dt))
          ++ st3 body (o + u K_ROTATION) (v "rotation_predicted0") ++ st3 body (o + u (K_ROTATION + 3)) (v "rotation_predicted1"))
        (st3 body o (ld3 body (o + u K_INERTIAL))
          ++ st3 body (o + u K_ROTATION) (ld3 body (o + u K_INERTIAL_ROTATION))
          ++ st3 body (o + u (K_ROTATION + 3)) (ld3 body (o + u (K_INERTIAL_ROTATION + 3)))) ]

/-- Velocities of body i from its pose change (BDF1); the spin from the logarithm of its turn. -/
def endStep : List SlangStmt :=
  let o := v "o"
  [ let1 U "o" (v "i" * u KB) ]
  ++ st3 body (o + u K_VELOCITY) (ld3 body o * (f 1.0 / pv 6))
  ++ [let1 F3 "w" (call "rotationVector" [ld3 body (o + u K_ROTATION), ld3 body (o + u (K_ROTATION + 3)),
        ld3 body (o + u K_START_ROTATION), ld3 body (o + u (K_START_ROTATION + 3))] * (f 1.0 / pv 6))]
  ++ st3 body (o + u K_SPIN) (v "w")

/-- Phases for a host that runs the sweep on several cores (sizes[4]): 0 the step start, 1 the primal update of
    bodies sizes[5]..sizes[6] at sweep sizes[7] (sets sizes[8] when one moved), 2 the dual of contacts
    sizes[5]..sizes[6], 3 the step end of bodies sizes[5]..sizes[6]; 4 the whole step on one core; 5 the step start
    of bodies sizes[5]..sizes[6] (after phase 0, the lists). -/
def mainFn : SlangFunctionDecl :=
  { attrs := [.shaderCompute, .numthreads 1 1 1], name := "main"
    params := [{ name := "tid", type := .vec .uint 3, semantic := .svDispatchThreadId }]
    body :=
      (let1 U "body_count" (call "int" [.index (v "sizes") (u 0)])
        :: let1 U "contact_count" (call "int" [.index (v "sizes") (u 1)])
        :: let1 U "iteration_count" (call "int" [.index (v "sizes") (u 2)])
        :: let1 U "phase" (call "int" [.index (v "sizes") (u 4)])
        :: let1 U "lo" (call "int" [.index (v "sizes") (u 5)])
        :: let1 U "hi" (call "int" [.index (v "sizes") (u 6)])
        :: ([0, 1, 2, 3, 4, 5, 6, 7]).map (fun k => let1 F s!"p{k}" (param k))) ++
      [ .ifThen (orE (eq (v "phase") (u 0)) (eq (v "phase") (u 4))) csr [] ] ++
      -- The first floor contact (the floor pass's records come last), from the floor body's own list.
      [ let1 U "first_floor_contact" (sel (lt (call "int" [.index (v "offsets") (v "body_count")]) (call "int" [.index (v "offsets") (v "body_count" + u 1)]))
          (call "int" [.index (v "list") (call "int" [.index (v "offsets") (v "body_count")])]) (v "contact_count"))
      , .ifThen (eq (v "phase") (u 4))
          [ forI "i" (u 0) (v "body_count") beginStep
          , forI "i" (u 0) (v "body_count" + u 1)
              (let1 F3 "rotation_delta_start" (call "rotationVector" [ld3 body (v "i" * u KB + u K_ROTATION),
                  ld3 body (v "i" * u KB + u (K_ROTATION + 3)), ld3 body (v "i" * u KB + u K_START_ROTATION),
                  ld3 body (v "i" * u KB + u (K_START_ROTATION + 3))])
                :: st3 body (v "i" * u KB + u K_ROTATION_CHANGE) (v "rotation_delta_start")) ] []
      -- Phase 5: the step start of bodies lo..hi (the range ending at nb also takes the floor's d0).
      , .ifThen (eq (v "phase") (u 5))
          [ forI "i" (v "lo") (v "hi") beginStep
          , forI "i" (v "lo") (v "hi" + sel (eq (v "hi") (v "body_count")) (u 1) (u 0))
              (let1 F3 "rotation_delta_start" (call "rotationVector" [ld3 body (v "i" * u KB + u K_ROTATION),
                  ld3 body (v "i" * u KB + u (K_ROTATION + 3)), ld3 body (v "i" * u KB + u K_START_ROTATION),
                  ld3 body (v "i" * u KB + u (K_START_ROTATION + 3))])
                :: st3 body (v "i" * u KB + u K_ROTATION_CHANGE) (v "rotation_delta_start")) ] []
      , .ifThen (eq (v "phase") (u 1))
          [ let1 U "it" (call "int" [.index (v "sizes") (u 7)])
          , let1 U "backward" (u 0)
          , let1 U "moved" (u 0)
          , forI "i" (v "lo") (v "hi") primal
          , .ifThen (eq (v "moved") (u 1)) [set (.index (v "sizes") (u 8)) (u 1)] [] ] []
      , .ifThen (eq (v "phase") (u 2))
          [ forI "c" (v "lo") (call "min" [v "hi", v "first_floor_contact"]) (dual false)
          , forI "c" (call "max" [v "lo", v "first_floor_contact"]) (v "hi") (dual true) ] []
      , .ifThen (eq (v "phase") (u 3)) [ forI "i" (v "lo") (v "hi") endStep ] []
      -- Spike knob: params[8] = rho > 0 adds Chebyshev acceleration (Wang 2015, as VBD) to the
      -- linear positions after each sweep: x = omega (x_hat - x_prev) + x_prev.
      , .ifThen (eq (v "phase") (u 4))
          [ let1 U "it" (u 0)
          , let1 U "moved" (u 1)
          , let1 F "rho" (param 8)
          , let1 U "backward" (u 0)
          , let1 F "omega" (f 1.0)
          , forI "i" (u 0) (v "body_count") (st3 cheb (v "i" * u 6) (ld3 body (v "i" * u KB))
              ++ st3 cheb (v "i" * u 6 + u 3) (ld3 body (v "i" * u KB)))
          , .whileLoop (andE (lt (v "it") (v "iteration_count")) (eq (v "moved") (u 1)))
              [ set (v "moved") (u 0)
              , forI "i" (u 0) (v "body_count") primal
              -- Spike knob sizes[9] = 1: symmetric Gauss-Seidel, a backward sweep after the forward one.
              , .ifThen (eq (call "int" [.index (v "sizes") (u 9)]) (u 1))
                  [ set (v "backward") (u 1)
                  , forI "r" (u 0) (v "body_count") (let1 U "i" (v "body_count" - u 1 - v "r") :: primal)
                  , set (v "backward") (u 0) ] []
              , .ifThen (gt (v "rho") (f 0.0))
                  [ set (v "omega") (sel (eq (v "it") (u 0)) (f 1.0)
                      (sel (eq (v "it") (u 1)) (f 2.0 / (f 2.0 - v "rho" * v "rho"))
                        (f 4.0 / (f 4.0 - v "rho" * v "rho" * v "omega"))))
                  , forI "i" (u 0) (v "body_count")
                      ([ let1 F3 "xh" (ld3 body (v "i" * u KB))
                       , let1 F3 "xp" (ld3 cheb (v "i" * u 6))
                       , let1 F3 "xn" (v "omega" * (v "xh" - v "xp") + v "xp") ]
                       ++ st3 body (v "i" * u KB) (v "xn")
                       ++ st3 cheb (v "i" * u 6) (ld3 cheb (v "i" * u 6 + u 3))
                       ++ st3 cheb (v "i" * u 6 + u 3) (v "xn")) ] []
              , forI "c" (u 0) (v "first_floor_contact") (dual false), forI "c" (v "first_floor_contact") (v "contact_count") (dual true)
              , set (v "it") (v "it" + u 1) ]
          , forI "i" (u 0) (v "body_count") endStep
          , set (.index (v "sizes") (u 3)) (call "uint" [v "it"]) ] [] ] }

def bnd (n : Nat) (name : String) (t : SlangType) : SlangBinding :=
  { name, type := t, binding := some n, space := some 0 }

def solveModule : SlangShaderModule :=
  { globals := [ bnd 0 "body" (.rwBuf F), bnd 1 "contact" (.rwBuf F), bnd 2 "offsets" (.rwBuf U),
                 bnd 3 "list" (.rwBuf U), bnd 4 "sizes" (.rwBuf U), bnd 5 "params" (.roBuf F), bnd 6 "cursor" (.rwBuf U),
                 bnd 7 "cvc" (.rwBuf F), bnd 8 "kf" (.rwBuf F), bnd 9 "colour" (.rwBuf U), bnd 10 "cheb" (.rwBuf F), bnd 11 "weld" (.rwBuf F) ]
    functions := [turnColumnFn, rotationVectorFn, mainFn] }

end AvbdSlang
