-- SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee
-- SPDX-License-Identifier: MIT
/-
Spike `avbd-bodies`, universal-gate layer: the AVBD **constraint row** is the physics NAND.

Every physical behaviour — rigid contact, a skeleton joint, a cloth spring, a cloth face — reduces to one
augmented-Lagrange row acting on one body:

    Row := (body, ∇C_lin, ∇C_ang, C, k, λ, unilateral?)

`C` is the scalar residual (0 ⇒ satisfied), `∇C` its Jacobian, `k` the (ramped) stiffness, `λ` the multiplier, and
`unilateral?` clamps the force ≤ 0 for a contact. The whole solver is one loop: gather every row into each body's
6×6 system `H += k ∇C∇Cᵀ`, `g += ∇C (k·C + λ)`, solve `H δ = −g`, then ascend `λ += k·C`. Like NAND generating all
boolean functions, this one row generates rigid bodies, articulated skeletons, and soft bodies — the three kinds are
just different bags of rows.

A row is also a **logic relation**: `row(kind, body, ∇C, C, k, λ)` is a tuple in the store, and "satisfy the
constraint" (`C → 0`) is unification up to a tolerance. So the same relational rows the microKanren evaluator reads
(one-engine Step 3c/8/9) are the rows the physics solver stamps — one gate spanning physics and logic.
-/
import Cube.Engine
open Cube

/-- The universal AVBD constraint row — the physics NAND. -/
structure Row where
  body : Nat
  jl : V3          -- linear Jacobian ∇C
  ja : V3          -- angular Jacobian ∇C
  c : Float        -- residual (0 = satisfied)
  k : Float        -- stiffness
  lam : Float      -- augmented-Lagrange multiplier
  unilateral : Bool

/-- A constraint, after its Force kernel has produced residual + per-endpoint Jacobian. `emit` compiles it to
    universal rows (the fabric solver's gather, made explicit). -/
inductive Constraint where
  | contact (body : Nat) (n : V3) (pen k lam : Float)                         -- rigid: 1 unilateral row
  | spring  (a b : Nat) (nAB : V3) (c k lam : Float)                          -- soft stretch: 2 bilateral rows
  | weld    (child parent : Nat) (clin cang : V3) (k : Float) (lam : Array Float) -- skeleton joint / pin: 6 rows (12 two-sided)

@[inline] def ex : V3 := ⟨1,0,0⟩
@[inline] def ey : V3 := ⟨0,1,0⟩
@[inline] def ez : V3 := ⟨0,0,1⟩
@[inline] def z3 : V3 := ⟨0,0,0⟩

/-- Compile any constraint to the universal row(s). Two-sided (momentum-conserving) welds also emit the parent's
    reaction rows; set `twoSided := false` for the one-sided (child-follows-parent) form. -/
def emit (twoSided : Bool) : Constraint → List Row
  | .contact body n pen k lam => [⟨body, n, z3, pen, k, lam, true⟩]
  | .spring a b nAB c k lam =>
      -- endpoint a's grad is −n̂(b−a), endpoint b's is +n̂(b−a); same k, same c, bilateral.
      [⟨a, ⟨-nAB.x,-nAB.y,-nAB.z⟩, z3, c, k, lam, false⟩, ⟨b, nAB, z3, c, k, lam, false⟩]
  | .weld child parent clin cang k lam =>
      let childRows :=
        [ ⟨child, ex, z3, clin.x, k, lam[0]!, false⟩, ⟨child, ey, z3, clin.y, k, lam[1]!, false⟩, ⟨child, ez, z3, clin.z, k, lam[2]!, false⟩
        , ⟨child, z3, ex, cang.x, k, lam[3]!, false⟩, ⟨child, z3, ey, cang.y, k, lam[4]!, false⟩, ⟨child, z3, ez, cang.z, k, lam[5]!, false⟩ ]
      if twoSided then childRows ++
        [ ⟨parent, ⟨-1,0,0⟩, z3, clin.x, k, lam[0]!, false⟩, ⟨parent, ⟨0,-1,0⟩, z3, clin.y, k, lam[1]!, false⟩, ⟨parent, ⟨0,0,-1⟩, z3, clin.z, k, lam[2]!, false⟩
        , ⟨parent, z3, ⟨-1,0,0⟩, cang.x, k, lam[3]!, false⟩, ⟨parent, z3, ⟨0,-1,0⟩, cang.y, k, lam[4]!, false⟩, ⟨parent, z3, ⟨0,0,-1⟩, cang.z, k, lam[5]!, false⟩ ]
      else childRows

/-- Stamp one universal row into a body's 6×6 system: `H += k ∇C∇Cᵀ`, `g += ∇C (k·C + λ)` (force clamped ≤ 0 if
    unilateral). This is the single gate the whole solver runs. -/
def stampRow (m : System) (r : Row) : System :=
  let f := r.k * r.c + r.lam
  let f := if r.unilateral then min f F_0_0 else f
  m.stamp r.jl r.ja r.k f

def main : IO Unit := do
  let lam6 : Array Float := #[0,0,0,0,0,0]
  let contact := Constraint.contact 0 ⟨0,1,0⟩ (-0.002) 1000.0 0.0   -- penetrating 2 mm
  let spring  := Constraint.spring 2 3 ⟨1,0,0⟩ 0.01 500.0 0.0
  let weld    := Constraint.weld 4 5 ⟨0.001,0,0⟩ ⟨0,0,0⟩ 1.0e6 lam6
  let cr := emit false contact
  let sr := emit false spring
  let wr1 := emit false weld
  let wr2 := emit true weld
  -- prove the gate runs physics: stamp a contact row into an empty system and read the force.
  let m0 : System := ⟨F_1_0,0,F_1_0,0,0,F_1_0, F_1_0,0,F_1_0,0,0,F_1_0, 0,0,0,0,0,0,0,0,0, z3, z3⟩
  let m := (cr.foldl stampRow m0)
  IO.println s!"\{\"spike\":\"avbd-bodies/universal-gate\",\"primitive\":\"augmented-Lagrange row (body, gradC, C, k, lambda, unilateral)\","
  IO.println s!" \"rows_per_constraint\":\{\"contact\":{cr.length},\"spring\":{sr.length},\"weld_one_sided\":{wr1.length},\"weld_two_sided\":{wr2.length}},"
  IO.println s!" \"gate_runs_physics\":\{\"contact_row_rhs_x\":{m.bl.x},\"contact_row_rhs_y\":{m.bl.y}},"
  IO.println s!" \"logic\":\"a row is the tuple row(kind,body,gradC,C,k,lambda); satisfy == C->0 == unification up to tolerance; same relations the microKanren evaluator reads\"}"
