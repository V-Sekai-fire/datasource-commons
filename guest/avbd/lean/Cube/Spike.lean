-- SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee
-- SPDX-License-Identifier: MIT
/-
Spike `preserve`: does the resident single-island AVBD sim launch a held cube's neighbours (issue #94)?

It drives a held cube as `Cube.tick` does, with `Cube.holdPoses` as the solve's driven targets, then `Cube.seedDriven` and `Cube.step`
(oracle path, `kernel := false`), and tables the neighbour's response against the hand speed. Two cases:
  * one touching neighbour swept horizontally at 1/3/6 m/s;
  * the #94 ground geometry: a 3x3 grid on the floor at a given pitch, centre dragged straight up at 6 m/s.
See spike/preserve/README.md for the numbers and what they mean.
-/
import Cube.Engine
open Cube

/-- Body `i` into a clean resting state at absolute `(x,y,z)`: cell 0, identity rotation, zero velocity. -/
def setBody (s : FloatArray) (i : Nat) (x y z : Float) : FloatArray := Id.run do
  let o := i * BS
  let mut s := s
  s := wr3 s (o + CELL) ⟨0,0,0⟩
  s := wr3 s o ⟨x,y,z⟩
  s := wrB s (o + ROTATION) Basis.identity
  s := wr3 s (o + VELOCITY) ⟨0,0,0⟩
  s := wr3 s (o + SPIN) ⟨0,0,0⟩
  s := wr3 s (o + START) ⟨x,y,z⟩
  s := wrB s (o + START_ROTATION) Basis.identity
  s := wr3 s (o + INERTIAL) ⟨x,y,z⟩
  s := wrB s (o + INERTIAL_ROTATION) Basis.identity
  s := wr3 s (o + PREVIOUS_VELOCITY) ⟨0,0,0⟩
  return s

/-- Hold cube 0 at `(-pitch,0.1,0)`, resting cube 1 at `(0,0.1,0)`; sweep the hand into cube 1 at closing speed
    `v` m/s. Returns (cube1 peak speed, cube1 final x, max x-overlap). -/
def runSweep (v : Float) (ticks : Nat) (pitch : Float := 0.205) : IO (Float × Float × Float) := do
  let mut w := Cube.reset 2 6 0 0 false
  let mut s := w.s
  s := setBody s 1 0.0 0.1 0.0
  s := setBody s 0 (-pitch) 0.1 0.0
  w := { w with s, held := #[true, false] }
  let mut peak1 := 0.0
  let mut overlap := 0.0
  for _ in [0:ticks] do
    let p0 := Cube.position w.s 0
    let hand := FloatArray.mk #[p0.x + v * Cube.DT, p0.y, p0.z, 1.0, 0.0, 0.0, 0.0, 0,0,0,0,0,0,0]
    w := { w with hand }
    w := Cube.seedDriven { w with targets := Cube.holdPoses w }
    w := Cube.step w
    let p1 := Cube.position w.s 1
    let p0b := Cube.position w.s 0
    let v1 := rd3 w.s (1 * BS + VELOCITY)
    peak1 := max peak1 (v1.dot v1).sqrt
    overlap := max overlap (0.2 - (p1.x - p0b.x))
  let p1 := Cube.position w.s 1
  return (peak1, p1.x, overlap)

/-- A `side`×`side` ground grid at `pitch`, resting on the floor. Hold the centre cube and drag it straight UP at
    `v` m/s (the #94 ground geometry). Returns (max neighbour peak speed, max neighbour horizontal displacement, the held
    cube's final height, so a hand that never lifted it shows). -/
def runGridDragUp (side : Nat) (pitch v : Float) (ticks : Nat) : IO (Float × Float × Float) := do
  let n := side * side
  let c := n / 2
  let mut w := Cube.reset n 6 0 0 false
  let mut s := w.s
  let half := ((side.toFloat) - 1.0) * 0.5
  for i in [0:n] do
    s := setBody s i (((i % side).toFloat - half) * pitch) 0.1 (((i / side).toFloat - half) * pitch)
  let mut held := Array.replicate n false
  held := held.set! c true
  w := { w with s, held }
  let start0 := w.s
  let mut peak := 0.0
  let mut disp := 0.0
  for _ in [0:ticks] do
    let p0 := Cube.position w.s c
    -- The hand of every cube, HAND each; only the held centre's is read.
    let hand := Cube.wrB (Cube.wr3 (FloatArray.mk (Array.replicate (n * Cube.HAND) 0.0)) (c * Cube.HAND)
      ⟨p0.x, p0.y + v * Cube.DT, p0.z⟩) (c * Cube.HAND + 3) Cube.Basis.identity
    w := { w with hand }
    w := Cube.seedDriven { w with targets := Cube.holdPoses w }
    w := Cube.step w
    for i in [0:n] do
      if i != c then
        let vi := rd3 w.s (i * BS + VELOCITY)
        peak := max peak (vi.dot vi).sqrt
        let pi := Cube.position w.s i
        let p0i := Cube.position start0 i
        disp := max disp ((pi.x - p0i.x)^2 + (pi.z - p0i.z)^2).sqrt
  return (peak, disp, (Cube.position w.s c).y)

def main : IO Unit := do
  IO.println "{\"spike\":\"preserve\",\"engine\":\"lean-avbd oracle (kernel=false)\","
  IO.println " \"swept_touching_neighbour\":["
  let mut first := true
  for v in [1.0, 3.0, 6.0] do
    let (peak, fx, ov) := ← runSweep v 120
    let sep := if first then "" else ","
    IO.println s!"{sep}\{\"hand_mps\":{v},\"neighbour_peak_mps\":{peak},\"ratio\":{peak/v},\"neighbour_final_x_m\":{fx},\"max_overlap_m\":{ov}}"
    first := false
  IO.println " ],"
  IO.println " \"ground_grid_centre_dragged_up\":["
  first := true
  for pitch in [0.525, 0.3, 0.21] do
    let (peak, disp, heldY) := ← runGridDragUp 3 pitch 6.0 120
    let sep := if first then "" else ","
    IO.println s!"{sep}\{\"pitch_m\":{pitch},\"gap_m\":{pitch-0.2},\"hand_up_mps\":6.0,\"max_neighbour_peak_mps\":{peak},\"max_neighbour_disp_m\":{disp},\"held_final_y_m\":{heldY}}"
    first := false
  IO.println " ]}"
