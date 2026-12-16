-- SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee
-- SPDX-License-Identifier: MIT
/-
Spike `weld-hold`: ONE weld primitive for every case. A weld couples a child body to a parent body at a fixed
local offset: `child = parent + offset`. The parent may be another dynamic body (a train car ahead) or an inert
kinematic frame (a hand / seat / vehicle), laid into the state after the floor. The error is
`Cube.cellDelta s parent child - offset` — the engine's own cell-relative formulation reused verbatim, so it keeps
micrometre precision anywhere in the Int64-micrometre cube. Children are swept in index order, so a chain
(car i's parent is car i-1) propagates within the solve like contacts. `Cube.step` is untouched.
-/
import Cube.Engine
open Cube

def WELD_K0 : Float := 1.0e8

/-- Weld linear error for child `i` with parent body `p` and local `offset` (3 per body): reuse `cellDelta`. -/
@[inline] def weldErr (s offset : FloatArray) (p i : Nat) : V3 :=
  ⟨cellDelta s p i 0 - offset.get! (i*3), cellDelta s p i 1 - offset.get! (i*3+1), cellDelta s p i 2 - offset.get! (i*3+2)⟩

def growBodies (s : FloatArray) (extra : Nat) : FloatArray := Id.run do
  let mut s := s
  for _ in [0:extra * BS] do s := s.push F_0_0
  return s

/-- Write `n` inert frame bodies at `base` from a 12-float-per-body array (cell, local, rotation columns c0 and c1). -/
def writeFrames (s frame : FloatArray) (n base : Nat) : FloatArray := Id.run do
  let mut s := s
  for j in [0:n] do
    let o := (base + j) * BS
    s := wr3 s (o + CELL) ⟨frame.get! (j*12), frame.get! (j*12+1), frame.get! (j*12+2)⟩
    s := wr3 s o ⟨frame.get! (j*12+3), frame.get! (j*12+4), frame.get! (j*12+5)⟩
    s := wrB s (o + ROTATION) (rdB frame (j*12+6))
  return s

/-- `primal` plus, for a coupled child (`parent[i] ≥ 0`), six weld rows toward `parent[i] + offset[i]`. -/
def primalWeld (base : Nat) (offsets list : Array Nat) (parent : Array Int) (offset wl wk : FloatArray)
    (s : FloatArray) (i : Nat) : FloatArray :=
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
  let m := if parent[i]! ≥ 0 then
      let p := parent[i]!.toNat
      let cl := weldErr s offset p i
      let ca := Basis.rotationVector q (rdB s (p * BS + ROTATION))
      let k := wk.get! i
      let fx := k * cl.x + wl.get! (i * 6)
      let fy := k * cl.y + wl.get! (i * 6 + 1)
      let fz := k * cl.z + wl.get! (i * 6 + 2)
      let gx := k * ca.x + wl.get! (i * 6 + 3)
      let gy := k * ca.y + wl.get! (i * 6 + 4)
      let gz := k * ca.z + wl.get! (i * 6 + 5)
      let m := ((m.stamp ⟨F_1_0,F_0_0,F_0_0⟩ ⟨F_0_0,F_0_0,F_0_0⟩ k fx).stamp ⟨F_0_0,F_1_0,F_0_0⟩ ⟨F_0_0,F_0_0,F_0_0⟩ k fy).stamp ⟨F_0_0,F_0_0,F_1_0⟩ ⟨F_0_0,F_0_0,F_0_0⟩ k fz
      ((m.stamp ⟨F_0_0,F_0_0,F_0_0⟩ ⟨F_1_0,F_0_0,F_0_0⟩ k gx).stamp ⟨F_0_0,F_0_0,F_0_0⟩ ⟨F_0_0,F_1_0,F_0_0⟩ k gy).stamp ⟨F_0_0,F_0_0,F_0_0⟩ ⟨F_0_0,F_0_0,F_1_0⟩ k gz
    else m
  let (dl, da) := m.solve (-m.bl) (-m.ba)
  wrB (wr3 s o (rd3 s o + dl)) (o + ROTATION) (q.turn da)

def weldDual (s offset wl : FloatArray) (parent : Array Int) (wkI beta : Float) (i : Nat) : FloatArray × Float := Id.run do
  let p := parent[i]!.toNat
  let q := rdB s (i * BS + ROTATION)
  let cl := weldErr s offset p i
  let ca := Basis.rotationVector q (rdB s (p * BS + ROTATION))
  let c := #[cl.x, cl.y, cl.z, ca.x, ca.y, ca.z]
  let mut wl := wl
  let mut mx := F_0_0
  for k in [0:6] do
    wl := wl.set! (i * 6 + k) (wkI * c[k]! + wl.get! (i * 6 + k))
    mx := max mx c[k]!.abs
  return (wl, min (wkI + beta * mx) PENALTY_MAX)

/-- `Cube.step`'s oracle branch with the general weld. `nFrames` inert kinematic parents (10 floats each in
    `framePoses`) are laid in after the floor; `parent[i]` is the parent body index of child `i` (-1 = free),
    `offset` its local offset (3 per body). -/
def stepWeld (w : World) (nFrames : Nat) (framePoses : FloatArray) (parent : Array Int) (offset wlIn wkIn : FloatArray)
    : World × FloatArray × FloatArray := Id.run do
  let count := w.count
  let bodyEnd := (count + 1) * BS
  let frameBase := count + 1
  let recStart := (count + 1 + nFrames) * BS
  let ns := floatPrefix w.s bodyEnd.toUSize bodyEnd.toUSize
  let (pairs, island) := broadphase ns count.toUSize (F_2_0 * BOUND + w.margin) ISLAND_REACH BOUND DT
  let (records, floorRanges, manifolds) := buildContacts ns w.records w.floorRanges w.manifolds pairs count.toUSize
    w.contacts.toUSize (contactParams w.margin w.penaltyMin w.gravity)
  let contacts := records.size / (CS * 4)
  let mut s := writeFrames (growBodies ns nFrames) framePoses nFrames frameBase
  s := appendRecords s records
  s := forRange (beginStep w.gravity) 0 count s
  let mut counts := Array.replicate (count + 2) 0
  for c in [0:contacts] do
    let o := recStart + c * CS
    counts := counts.modify (toIndex (s.get! o)) (· + 1)
    counts := counts.modify (toIndex (s.get! (o + 1))) (· + 1)
  let mut offsets := Array.replicate (count + 2) 0
  for i in [0:count + 1] do offsets := offsets.set! (i + 1) (offsets[i]! + counts[i]!)
  let mut cursor := offsets
  let mut list := Array.replicate (offsets[count + 1]!) 0
  for c in [0:contacts] do
    let o := recStart + c * CS
    let a := toIndex (s.get! o); let b := toIndex (s.get! (o + 1))
    list := list.set! cursor[a]! c; cursor := cursor.modify a (· + 1)
    list := list.set! cursor[b]! c; cursor := cursor.modify b (· + 1)
  let mut wl := wlIn
  for j in [0:count * 6] do wl := wl.set! j (wl.get! j * GAMMA)
  let mut wk := wkIn
  for _ in [0:w.iterations] do
    let before := s
    s := forRange (primalWeld recStart offsets list parent offset wl wk) 0 count s
    s := forRange (dual w.beta recStart) 0 contacts s
    for i in [0:count] do
      if parent[i]! ≥ 0 then
        let (wl', wkI) := weldDual s offset wl parent (wk.get! i) w.beta i
        wl := wl'; wk := wk.set! i wkI
    if !movedAQuantum before s count then break
  s := forRange endStep 0 count s
  s := carryCells s count.toUSize
  let records := recordsOf s recStart.toUSize (contacts * CS).toUSize
  return ({ w with s := floatPrefix s bodyEnd.toUSize bodyEnd.toUSize, records, floorRanges, contacts, manifolds, island, contactsLastStep := contacts }, wl, wk)

def wSetC (s : FloatArray) (i : Nat) (cx cy cz x y z : Float) : FloatArray := Id.run do
  let o := i * BS
  let mut s := s
  s := wr3 s (o + CELL) ⟨cx,cy,cz⟩; s := wr3 s o ⟨x,y,z⟩; s := wrB s (o + ROTATION) Basis.identity
  s := wr3 s (o + VELOCITY) ⟨0,0,0⟩; s := wr3 s (o + SPIN) ⟨0,0,0⟩
  s := wr3 s (o + START) ⟨x,y,z⟩; s := wrB s (o + START_ROTATION) Basis.identity
  s := wr3 s (o + INERTIAL) ⟨x,y,z⟩; s := wrB s (o + INERTIAL_ROTATION) Basis.identity; s := wr3 s (o + PREVIOUS_VELOCITY) ⟨0,0,0⟩
  return s
@[inline] def wSet (s : FloatArray) (i : Nat) (x y z : Float) : FloatArray := wSetC s i 0 0 0 x y z
/-- One kinematic parent at `frameBase = count+1` holding local `(x,y,z)` in cell `(cx,cy,cz)`. -/
def pose1 (cx cy cz x y z : Float) : FloatArray := FloatArray.mk #[cx,cy,cz, x,y,z, 1.0,0.0,0.0, 0.0,1.0,0.0]

/-- Hold a floating cube in cell `cellM`, welded to a kinematic parent 0.05 m ahead. Local tracking error (m). -/
def holdAtCell (cellM : Float) (ticks : Nat) : IO Float := do
  let mut w := Cube.reset 1 6 0 0 false
  w := { w with s := wSetC w.s 0 cellM 0 0 0.0 1.0 0.0, held := #[true] }
  let framePoses := pose1 cellM 0 0 0.05 1.0 0.0   -- parent body index 2 (count+1)
  let parent : Array Int := #[2]; let offset := FloatArray.mk #[0.0,0.0,0.0]
  let mut wl := FloatArray.mk (Array.replicate 6 0.0); let mut wk := FloatArray.mk (Array.replicate 1 WELD_K0)
  for _ in [0:ticks] do
    let (w', wl', wk') := stepWeld w 1 framePoses parent offset wl wk
    w := w'; wl := wl'; wk := wk'
  return ((rd3 w.s 0).x - 0.05).abs

def holdTrail (ticks : Nat) : IO (Float × Float) := do
  let mut wd := Cube.reset 1 6 0 0 false
  wd := { wd with s := wSet wd.s 0 0.0 1.0 0.0, held := #[true], hand := FloatArray.mk #[0.0,1.0,0.0, 1.0,0.0,0.0, 0.0,1.0,0.0] }
  for _ in [0:ticks] do
    wd := { wd with targets := Cube.holdPoses wd }; wd := Cube.seedDriven wd; wd := Cube.step wd
  let dErr := ((Cube.position wd.s 0).y - 1.0).abs
  let mut ww := Cube.reset 1 6 0 0 false
  ww := { ww with s := wSet ww.s 0 0.0 1.0 0.0, held := #[true] }
  let framePoses := pose1 0 0 0 0.0 1.0 0.0; let parent : Array Int := #[2]; let offset := FloatArray.mk #[0.0,0.0,0.0]
  let mut wl := FloatArray.mk (Array.replicate 6 0.0); let mut wk := FloatArray.mk (Array.replicate 1 WELD_K0)
  for _ in [0:ticks] do
    let (w', wl', wk') := stepWeld ww 1 framePoses parent offset wl wk
    ww := w'; wl := wl'; wk := wk'
  return (dErr, ((Cube.position ww.s 0).y - 1.0).abs)

def holdSweep (useWeld : Bool) (v : Float) (ticks : Nat) : IO (Float × Float) := do
  let mut w := Cube.reset 2 6 0 0 false
  w := { w with s := (wSet (wSet w.s 1 0.0 0.1 0.0) 0 (-0.205) 0.1 0.0), held := #[true, false] }
  let parent : Array Int := #[3, -1]    -- cube 0 welded to parent body 3 (count+1); cube 1 free
  let offset := FloatArray.mk #[0.0,0.0,0.0, 0.0,0.0,0.0]
  let mut wl := FloatArray.mk (Array.replicate (w.count * 6) 0.0); let mut wk := FloatArray.mk (Array.replicate w.count WELD_K0)
  let mut peak := 0.0; let mut overlap := 0.0
  for _ in [0:ticks] do
    if useWeld then
      -- seed the held cube's velocity toward the frame so the broadphase's predictive reach covers the sweep.
      w := { w with s := wr3 w.s (0*BS+VELOCITY) ⟨v, 0.0, 0.0⟩ }
      let framePoses := pose1 (rd3 w.s (0*BS+CELL)).x 0 0 ((rd3 w.s 0).x + v*DT) 0.1 0.0
      let (w', wl', wk') := stepWeld w 1 framePoses parent offset wl wk
      w := w'; wl := wl'; wk := wk'
    else
      let p0 := Cube.position w.s 0
      w := { w with hand := FloatArray.mk #[p0.x + v*DT, p0.y, p0.z, 1.0,0.0,0.0, 0.0,1.0,0.0] }
      w := { w with targets := Cube.holdPoses w }; w := Cube.seedDriven w; w := Cube.step w
    let p1 := Cube.position w.s 1; let p0b := Cube.position w.s 0; let v1 := rd3 w.s (1 * BS + VELOCITY)
    peak := max peak (v1.dot v1).sqrt; overlap := max overlap (0.2 - (p1.x - p0b.x))
  return (peak, overlap)

def TRAIN_SPACING : Float := 0.5
/-- A linked train: car 0 welded to a kinematic locomotive frame accelerating at `accel`; car i welded to car i-1
    at `TRAIN_SPACING` — one weld primitive, body-on-body, swept in order so the pull propagates. -/
def holdTrain (cars : Nat) (cellM accel : Float) (ticks : Nat) : IO (Float × Float) := do
  let mut w := Cube.reset cars 6 0 0 false
  let mut s := w.s
  for i in [0:cars] do s := wSetC s i cellM 0 0 (-(i.toFloat) * TRAIN_SPACING) 1.0 0.0
  w := { w with s, held := Array.replicate cars true, gravity := 0.0 }
  -- car 0's parent is the frame body at index cars+1; car i's parent is car i-1.
  let parent : Array Int := (Array.range cars).map (fun i => if i == 0 then (Int.ofNat (cars+1)) else Int.ofNat (i-1))
  let mut offset := FloatArray.mk (Array.replicate (cars*3) 0.0)
  for i in [1:cars] do offset := offset.set! (i*3) (-TRAIN_SPACING)   -- car i is -spacing in x from car i-1
  let mut wl := FloatArray.mk (Array.replicate (cars * 6) 0.0); let mut wk := FloatArray.mk (Array.replicate cars WELD_K0)
  let mut hx := 0.0; let mut hv := 0.0; let mut worstLag := 0.0; let mut worstGap := 0.0
  for t in [0:ticks] do
    hv := hv + accel * DT; hx := hx + hv * DT
    let framePoses := pose1 cellM 0 0 hx 1.0 0.0
    let (w', wl', wk') := stepWeld w 1 framePoses parent offset wl wk
    w := w'; wl := wl'; wk := wk'
    if t * 2 >= ticks then
      for i in [0:cars] do
        let lx := (rd3 w.s (i * BS)).x
        worstLag := max worstLag (lx - (hx - (i.toFloat) * TRAIN_SPACING)).abs
        if i > 0 then worstGap := max worstGap (((rd3 w.s ((i-1) * BS)).x - lx) - TRAIN_SPACING).abs
  return (worstLag, worstGap)

def main : IO Unit := do
  let (dTrack, wTrack) ← holdTrail 200
  let e0 ← holdAtCell 0.0 200
  let eKm ← holdAtCell 1.0e6 200
  let eAu ← holdAtCell 1.5e11 200
  let (lag0, gap0) ← holdTrain 5 0.0 8.0 300
  let (lagAu, gapAu) ← holdTrain 5 1.5e11 8.0 300
  let (dPeak, dOv) ← holdSweep false 6.0 120
  let (wPeak, wOv) ← holdSweep true 6.0 120
  IO.println s!"\{\"spike\":\"weld-hold\",\"cellDelta_reuse\":true,\"one_primitive\":\"child=parent+offset\","
  IO.println s!" \"hold_tracking_um\":\{\"driven_target\":{dTrack*1.0e6},\"weld\":{wTrack*1.0e6},\"old_driveHeld_g_dt2\":{9.81*DT*DT*1.0e6}},"
  IO.println s!" \"cell_relative_weld_tracking_um\":\{\"origin\":{e0*1.0e6},\"1000km\":{eKm*1.0e6},\"1AU\":{eAu*1.0e6}},"
  IO.println s!" \"linked_train_5cars_a8_um\":\{\"origin_lag\":{lag0*1.0e6},\"origin_gap\":{gap0*1.0e6},\"1AU_lag\":{lagAu*1.0e6},\"1AU_gap\":{gapAu*1.0e6}},"
  IO.println s!" \"pushing_hold_sweep_6mps\":\{\"driven_peak_mps\":{dPeak},\"driven_overlap_mm\":{dOv*1000.0},\"weld_peak_mps\":{wPeak},\"weld_overlap_mm\":{wOv*1000.0}}}"
