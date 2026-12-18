-- SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee
-- SPDX-License-Identifier: MIT
/-
Spike `avbd-bodies`: ONE AVBD/VBD solver for rigid bodies, soft bodies, and skeletons — all at once.

AVBD was extracted from the fabric solver (V-Sekai-fire/interactor-drape-guest, `Cloth.Avbd`), whose VBD pipeline
is per-element: a `<Constraint>Force` (gradient + Gauss–Newton Hessian block) gathered into a per-element system,
solved, then an augmented-Lagrange `<Constraint>DualUpdate`. The cube solver's `System.stamp`/`primal`/`dual` is the
same pipeline with a 6×6 (rotation) block. `stepAll` here puts every constraint kind in one per-body sweep:

  * contacts  (rigid bodies, from the kernel narrowphase, unilateral)
  * welds     (skeleton ball-joints and pins/attachments: 6 bilateral rows to a parent body, error via cellDelta)
  * springs   (soft-body stretch; ported from interactor-drape-guest `SpringForce.lean`, DiffCloth:
               grad = k·c·n, GN Hess = k·n nᵀ, AL λ += γ·c  ==  System.stamp jl=±n k f=k·c+λ)

One world holds a rigid cube on the floor, a welded bone chain, and a sprung cloth; `stepAll` steps them together.
See spike/avbd-bodies/README.md.
-/
import Cube.Engine
open Cube

@[inline] def apos (s : FloatArray) (i : Nat) : V3 := rd3 s (i * BS + CELL) + rd3 s (i * BS)
@[inline] def weldErrB (s offset : FloatArray) (p i : Nat) : V3 :=
  ⟨cellDelta s p i 0 - offset.get! (i*3), cellDelta s p i 1 - offset.get! (i*3+1), cellDelta s p i 2 - offset.get! (i*3+2)⟩

def growBodies (s : FloatArray) (extra : Nat) : FloatArray := Id.run do
  let mut s := s
  for _ in [0:extra * BS] do s := s.push F_0_0
  return s
def writeFrames (s frame : FloatArray) (n base : Nat) : FloatArray := Id.run do
  let mut s := s
  for j in [0:n] do
    let o := (base + j) * BS
    s := wr3 s (o + CELL) ⟨frame.get! (j*12), frame.get! (j*12+1), frame.get! (j*12+2)⟩
    s := wr3 s o ⟨frame.get! (j*12+3), frame.get! (j*12+4), frame.get! (j*12+5)⟩
    s := wrB s (o + ROTATION) (rdB frame (j*12+6))
  return s
def wSetC (s : FloatArray) (i : Nat) (cx cy cz x y z : Float) : FloatArray := Id.run do
  let o := i * BS; let mut s := s
  s := wr3 s (o+CELL) ⟨cx,cy,cz⟩; s := wr3 s o ⟨x,y,z⟩; s := wrB s (o + ROTATION) Basis.identity
  s := wr3 s (o + VELOCITY) ⟨0,0,0⟩; s := wr3 s (o + SPIN) ⟨0,0,0⟩
  s := wr3 s (o + START) ⟨x,y,z⟩; s := wrB s (o + START_ROTATION) Basis.identity
  s := wr3 s (o + INERTIAL) ⟨x,y,z⟩; s := wrB s (o + INERTIAL_ROTATION) Basis.identity; s := wr3 s (o + PREVIOUS_VELOCITY) ⟨0,0,0⟩
  return s
@[inline] def wSet (s : FloatArray) (i : Nat) (x y z : Float) : FloatArray := wSetC s i 0 0 0 x y z
def WELD_K0 : Float := PENALTY_MIN
def SPRING_K0 : Float := PENALTY_MIN

/-- Unified step: contacts (from the kernel) + welds (`parent[i] ≥ 0`, offset, AL `wl`/`wk`) + stretch springs
    (`(a,b,restLen)`, AL `sLam`/`sK`), all stamped into one per-body 6×6 VBD system. `nFrames` inert kinematic
    parents laid in after the floor from `framePoses`. -/
def stepAll (w : World) (nFrames : Nat) (framePoses : FloatArray) (parent : Array Int) (offset : FloatArray)
    (springs : Array (Nat × Nat × Float)) (wlIn wkIn sLamIn sKIn : FloatArray)
    : World × FloatArray × FloatArray × FloatArray × FloatArray := Id.run do
  let count := w.count
  let bodyEnd := (count + 1) * BS
  let frameBase := count + 1
  let recStart := (count + 1 + nFrames) * BS
  let ns := floatPrefix w.s bodyEnd.toUSize bodyEnd.toUSize
  let (pairs, island) := broadphase ns count.toUSize (F_2_0 * BOUND + w.margin) ISLAND_REACH BOUND DT
  let (records, floorRanges, manifolds) := buildContacts ns w.records w.floorRanges w.manifolds pairs count.toUSize
    w.contacts.toUSize (contactParams w.margin w.penaltyMin w.gravity)
  let contacts := records.size / (CS * 4)
  let mut s := appendRecords (writeFrames (growBodies ns nFrames) framePoses nFrames frameBase) records
  s := forRange (beginStep w.gravity) 0 count s
  let mut counts := Array.replicate (count + 2) 0
  for c in [0:contacts] do
    let o := recStart + c * CS
    counts := counts.modify (toIndex (s.get! o)) (· + 1); counts := counts.modify (toIndex (s.get! (o + 1))) (· + 1)
  let mut offsets := Array.replicate (count + 2) 0
  for i in [0:count + 1] do offsets := offsets.set! (i + 1) (offsets[i]! + counts[i]!)
  let mut cursor := offsets
  let mut list := Array.replicate (offsets[count + 1]!) 0
  for c in [0:contacts] do
    let o := recStart + c * CS; let a := toIndex (s.get! o); let b := toIndex (s.get! (o + 1))
    list := list.set! cursor[a]! c; cursor := cursor.modify a (· + 1)
    list := list.set! cursor[b]! c; cursor := cursor.modify b (· + 1)
  let mut wl := wlIn
  for j in [0:count * 6] do wl := wl.set! j (wl.get! j * GAMMA)
  let mut wk := wkIn
  let mut sLam := sLamIn
  for j in [0:springs.size] do sLam := sLam.set! j (sLam.get! j * GAMMA)
  let mut sK := sKIn
  for _ in [0:w.iterations] do
    -- primal: one 6×6 system per body from inertia + contacts + weld + springs.
    for i in [0:count] do
      let o := i * BS
      let mass := s.get! (o + MASS_SLOT); let moment := s.get! (o + MOMENT_SLOT)
      let ih2 := F_1_0 / (DT * DT); let ml := mass * ih2; let ma := moment * ih2
      let q := rdB s (o + ROTATION)
      let mut m : System := ⟨ml, F_0_0, ml, F_0_0, F_0_0, ml, ma, F_0_0, ma, F_0_0, F_0_0, ma, F_0_0, F_0_0, F_0_0, F_0_0, F_0_0, F_0_0, F_0_0, F_0_0, F_0_0,
        (rd3 s o - rd3 s (o + INERTIAL)) * ml, Basis.rotationVector q (rdB s (o + INERTIAL_ROTATION)) * ma⟩
      m := gather s recStart i list offsets[i]! offsets[i+1]! m
      if parent[i]! ≥ 0 then
        let p := parent[i]!.toNat
        let cl := weldErrB s offset p i
        let ca := Basis.rotationVector q (rdB s (p * BS + ROTATION))
        let k := wk.get! i
        m := ((m.stamp ⟨F_1_0,F_0_0,F_0_0⟩ ⟨F_0_0,F_0_0,F_0_0⟩ k (k*cl.x+wl.get! (i*6))).stamp ⟨F_0_0,F_1_0,F_0_0⟩ ⟨F_0_0,F_0_0,F_0_0⟩ k (k*cl.y+wl.get! (i*6+1))).stamp ⟨F_0_0,F_0_0,F_1_0⟩ ⟨F_0_0,F_0_0,F_0_0⟩ k (k*cl.z+wl.get! (i*6+2))
        m := ((m.stamp ⟨F_0_0,F_0_0,F_0_0⟩ ⟨F_1_0,F_0_0,F_0_0⟩ k (k*ca.x+wl.get! (i*6+3))).stamp ⟨F_0_0,F_0_0,F_0_0⟩ ⟨F_0_0,F_1_0,F_0_0⟩ k (k*ca.y+wl.get! (i*6+4))).stamp ⟨F_0_0,F_0_0,F_0_0⟩ ⟨F_0_0,F_0_0,F_1_0⟩ k (k*ca.z+wl.get! (i*6+5))
      for c in [0:springs.size] do
        let (a, b, restL) := springs[c]!
        if a == i || b == i then
          let other := if a == i then b else a
          let d := apos s other - apos s i
          let len := (d.dot d).sqrt
          if len > F_1_0em300 then
            let n := d * (F_1_0 / len); let cc := len - restL; let k := sK.get! c
            m := m.stamp ⟨-n.x,-n.y,-n.z⟩ ⟨F_0_0,F_0_0,F_0_0⟩ k (k * cc + sLam.get! c)
      let (dl, da) := m.solve (-m.bl) (-m.ba)
      s := wrB (wr3 s o (rd3 s o + dl)) (o + ROTATION) (q.turn da)
    -- dual: AL ascent + penalty ramp for every constraint kind.
    s := forRange (dual w.beta recStart) 0 contacts s
    for i in [0:count] do
      if parent[i]! ≥ 0 then
        let p := parent[i]!.toNat
        let cl := weldErrB s offset p i
        let ca := Basis.rotationVector (rdB s (i*BS+ROTATION)) (rdB s (p*BS+ROTATION))
        let cc := #[cl.x,cl.y,cl.z,ca.x,ca.y,ca.z]
        let k := wk.get! i; let mut mx := F_0_0
        for r in [0:6] do wl := wl.set! (i*6+r) (k*cc[r]! + wl.get! (i*6+r)); mx := max mx cc[r]!.abs
        wk := wk.set! i (min (k + w.beta*mx) PENALTY_MAX)
    for c in [0:springs.size] do
      let (a, b, restL) := springs[c]!
      let d := apos s b - apos s a; let cc := (d.dot d).sqrt - restL; let k := sK.get! c
      sLam := sLam.set! c (k*cc + sLam.get! c); sK := sK.set! c (min (k + w.beta*cc.abs) PENALTY_MAX)
  s := forRange endStep 0 count s
  s := carryCells s count.toUSize
  let records := recordsOf s recStart.toUSize (contacts * CS).toUSize
  return ({ w with s := floatPrefix s bodyEnd.toUSize bodyEnd.toUSize, records, floorRanges, contacts, manifolds, island, contactsLastStep := contacts }, wl, wk, sLam, sK)

/-! ## Universal gate -/

/-- A scene the gate can run: bodies already placed in `w.s`, the kinematic frames, and the constraint config. -/
structure Scene where
  w : World
  nFrames : Nat
  framePoses : FloatArray
  parent : Array Int
  offset : FloatArray
  springs : Array (Nat × Nat × Float)

/-- Worst constraint residual (metres) over welds, springs, and floor contacts, plus whether every body is at rest. -/
def residual (sc : Scene) (w : World) : Float × Bool := Id.run do
  let count := w.count
  let mut r := 0.0
  let mut rest := true
  for i in [0:count] do
    let v := rd3 w.s (i*BS+VELOCITY)
    if (v.dot v).sqrt > 0.02 then rest := false
    if sc.parent[i]! ≥ 0 then
      let p := sc.parent[i]!.toNat
      -- a frame parent (index ≥ count+1) is stripped from w.s; read its pose from framePoses.
      let parentAbs : V3 :=
        if p ≥ count + 1 then
          let j := p - (count + 1)
          ⟨sc.framePoses.get! (j*12) + sc.framePoses.get! (j*12+3),
           sc.framePoses.get! (j*12+1) + sc.framePoses.get! (j*12+4),
           sc.framePoses.get! (j*12+2) + sc.framePoses.get! (j*12+5)⟩
        else apos w.s p
      let off : V3 := ⟨sc.offset.get! (i*3), sc.offset.get! (i*3+1), sc.offset.get! (i*3+2)⟩
      let e := apos w.s i - (parentAbs + off)
      r := max r (e.dot e).sqrt
    -- a free body touching the floor: penetration below rest height
    if sc.parent[i]! < 0 then
      let pen := HALF - (Cube.position w.s i).y
      if pen > 0.0 then r := max r pen
  for c in [0:sc.springs.size] do
    let (a, b, restL) := sc.springs[c]!
    let d := apos w.s b - apos w.s a
    r := max r ((d.dot d).sqrt - restL).abs
  return (r, rest)

/-- Run the scene to rest and gate it: pass iff at rest and worst residual ≤ `tol` metres. -/
def runGate' (sc : Scene) (ticks : Nat) (tol : Float) (broken : Bool) : IO (Bool × Float × Bool) := do
  let mut w := sc.w
  let n := w.count
  -- a broken control solves with NO constraints, then is measured against the intended ones (must go red).
  let solveParent := if broken then (Array.replicate n (-1 : Int)) else sc.parent
  let solveSprings := if broken then (#[] : Array (Nat × Nat × Float)) else sc.springs
  let mut wl := FloatArray.mk (Array.replicate (n*6) 0.0); let mut wk := FloatArray.mk (Array.replicate n WELD_K0)
  let mut sLam := FloatArray.mk (Array.replicate solveSprings.size 0.0); let mut sK := FloatArray.mk (Array.replicate solveSprings.size SPRING_K0)
  for _ in [0:ticks] do
    let (w', a,b,c,d) := stepAll w sc.nFrames sc.framePoses solveParent sc.offset solveSprings wl wk sLam sK
    w := w'; wl := a; wk := b; sLam := c; sK := d
  let (r, rest) := residual sc w
  return (rest && r ≤ tol && !r.isNaN, r, rest)

def runGate (sc : Scene) (ticks : Nat) (tol : Float) : IO (Bool × Float × Bool) := runGate' sc ticks tol false

/-! ### Scenes -/

def sceneRigid : Scene := Id.run do
  let mut w := Cube.reset 1 6 0 0 false
  w := { w with s := wSet w.s 0 0.0 0.6 0.0, iterations := 20 }
  return { w, nFrames := 0, framePoses := FloatArray.mk #[], parent := #[(-1)], offset := FloatArray.mk #[0,0,0], springs := #[] }

def sceneSkeleton (n : Nat) (boneLen : Float) (weldSign : Float) : Scene := Id.run do
  let mut w := Cube.reset n 6 0 0 false
  let mut st := w.s
  for i in [0:n] do st := wSet st i ((i.toFloat+1.0)*boneLen) 2.0 0.0
  w := { w with s := st, iterations := 20 }
  let par : Array Int := (Array.range n).map (fun i => if i==0 then Int.ofNat (n+1) else Int.ofNat (i-1))
  let mut off := FloatArray.mk (Array.replicate (n*3) 0.0)
  for i in [0:n] do off := off.set! (i*3) (weldSign * boneLen)   -- planted control flips the sign
  return { w, nFrames := 1, framePoses := FloatArray.mk #[0,0,0, 0.0,2.0,0.0, 1,0,0, 0,1,0], parent := par, offset := off, springs := #[] }

def sceneSoft (g : Nat) (h : Float) (withSprings : Bool) : Scene := Id.run do
  let n := g*g
  let mut w := Cube.reset n 6 0 0 false
  let mut st := w.s
  for r in [0:g] do
    for col in [0:g] do st := wSet st (r*g+col) (col.toFloat*h) (3.0 - r.toFloat*h) 0.0
  w := { w with s := st, iterations := 20 }
  let mut par : Array Int := Array.replicate n (-1)
  for col in [0:g] do par := par.set! col (Int.ofNat (n+1+col))   -- top row pinned
  let mut fp := FloatArray.mk (Array.replicate (g*12) 0.0)
  for col in [0:g] do
    let b := col*12
    fp := ((((fp.set! b 0.0).set! (b+3) (col.toFloat*h)).set! (b+4) 3.0).set! (b+6) 1.0).set! (b+10) 1.0
  let mut springs : Array (Nat × Nat × Float) := #[]
  if withSprings then
    for r in [0:g] do
      for col in [0:g] do
        let i := r*g+col
        if col+1<g then springs := springs.push (i,i+1,h)
        if r+1<g then springs := springs.push (i,i+g,h)
  return { w, nFrames := g, framePoses := fp, parent := par, offset := FloatArray.mk (Array.replicate (n*3) 0.0), springs }

def row (name : String) (res : Bool × Float × Bool) : String :=
  let (pass, r, rest) := res
  s!"\{\"case\":\"{name}\",\"pass\":{pass},\"worst_residual_mm\":{r*1000.0},\"at_rest\":{rest}}"

def main : IO Unit := do
  let tol := 0.001
  let rigid ← runGate sceneRigid 160 tol
  let skel  ← runGate (sceneSkeleton 5 0.4 1.0) 400 tol
  let soft  ← runGate (sceneSoft 4 0.3 true) 400 tol
  let cSkel ← runGate' (sceneSkeleton 5 0.4 1.0) 400 tol true   -- welds disabled, measured against intent
  let cSoft ← runGate' (sceneSoft 4 0.3 true) 400 tol true       -- springs disabled, measured against intent
  IO.println ("{\"gate\":\"avbd-universal\",\"rule\":\"at rest and worst constraint residual <= 1mm\",\"cases\":["
    ++ row "rigid_cube" rigid ++ "," ++ row "skeleton_chain" skel ++ "," ++ row "soft_cloth" soft
    ++ "],\"planted_controls_must_fail\":["
    ++ row "skeleton_welds_disabled" cSkel ++ "," ++ row "soft_springs_disabled" cSoft ++ "]}")
