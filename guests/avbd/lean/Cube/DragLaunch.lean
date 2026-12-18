-- SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee
-- SPDX-License-Identifier: MIT
/-
Spike `drag-launch` (hidama-netphysd#94): replay a recorded live drag (the island's cubes and the page's hand) in the
engine, the way `Cube.tick` holds a cube (`holdPoses`, `seedDriven`, `step`), and switch one factor at a time to
isolate what launches the held cube's neighbours. See spike/drag-launch/README.md.
-/
import Cube.Engine
open Cube

/-- Body `i` at rest at `p`: cell 0, identity rotation, zero velocity. -/
def restBody (s : FloatArray) (i : Nat) (p : V3) : FloatArray := Id.run do
  let o := i * BS
  let mut s := wr3 s (o + CELL) ⟨0, 0, 0⟩
  for (k, v) in [(0, p), (7, ⟨0,0,0⟩), (10, ⟨0,0,0⟩), (13, p), (20, p), (27, ⟨0,0,0⟩)] do s := wr3 s (o + k) v
  for k in [3, 16, 23] do s := wrQ s (o + k) ⟨1, 0, 0, 0⟩
  return s

def um (t : String) : Float := Float.ofInt ((t.trimAscii.toString).toInt?.getD 0) / 1.0e6

/-- The replay: cube positions, the held index, and the hand as (seconds after the grab, wire position). -/
def readReplay (path : String) : IO (Array V3 × Nat × Array (Float × V3)) := do
  let lines := (← IO.FS.lines path).filter (· ≠ "")
  let head := lines[0]!.splitOn " "
  let n := head[0]!.toNat!
  let held := head[1]!.trim.toNat!
  let v3 (ws : List String) (k : Nat) : V3 := ⟨um ws[k]!, um ws[k+1]!, um ws[k+2]!⟩
  let cubes := (lines.extract 1 (n + 1)).map (fun l => v3 (l.splitOn " ") 0)
  let hand := (lines.extract (n + 1) lines.size).map (fun l => let ws := l.splitOn " "; (um ws[0]!, v3 ws 1))
  return (cubes, held, hand)

structure Variant where
  name : String
  kernel : Bool := true      -- the Slang kernel, as live runs; false is the Lean oracle
  sleep : Bool := true       -- island sleep, as live runs
  jump : Bool := true        -- the hand starts where the page's drag plane is (live); false starts it at the cube
  seed : Bool := true        -- seedDriven before step, as tick does
  driveSpeed : Float := LIGHT_SPEED -- the fastest the held cube is driven toward the hand (m/s)
  engine : Bool := false     -- Cube.holdPoses itself, given the page's hand speed (0 at the grab, then between samples)

/-- holdPoses with the position step capped at `speed` (the rotation as holdPoses has it). -/
def holdPosesAt (w : World) (speed : Float) : FloatArray := Id.run do
  let mut t := holdPoses w
  for i in [0:w.count] do
    if t.get! (i * 8) != 0.0 then
      let here := position w.s i
      let p : V3 := ⟨t.get! (i * 8 + 1), t.get! (i * 8 + 2), t.get! (i * 8 + 3)⟩
      let d := p - here
      let len := (d.dot d).sqrt
      let reach := speed * DT
      let p := if len > reach then here + d * (reach / len) else p
      t := ((t.set! (i * 8 + 1) p.x).set! (i * 8 + 2) p.y).set! (i * 8 + 3) p.z
  return t

def run (v : Variant) (cubes : Array V3) (held : Nat) (hand : Array (Float × V3)) : IO Unit := do
  let n := cubes.size
  let mut w := Cube.reset n 6 0 0 v.kernel
  let mut s := w.s
  for i in [0:n] do s := restBody s i cubes[i]!
  w := { w with s, sleep := v.sleep }
  let offset : V3 := if v.jump then ⟨0,0,0⟩ else cubes[held]! - hand[0]!.2
  let release := hand[hand.size - 1]!.1
  let ticks := (release / DT).toUInt64.toNat + 192
  let start := w.s
  let mut peak : Array Float := Array.replicate n 0.0
  let mut far : Array Float := Array.replicate n 0.0
  let mut firstLaunch : Option Nat := none
  let mut k := 0
  for t in [0:ticks] do
    let time := t.toFloat * DT
    while k + 1 < hand.size && hand[k + 1]!.1 <= time do k := k + 1
    let holding := time < release
    let mut handArr := FloatArray.mk (Array.replicate (n * 7) 0.0)
    if holding then
      let p := hand[k]!.2 + offset
      for (c, x) in [(0, p.x), (1, p.y), (2, p.z), (3, 1.0)] do handArr := handArr.set! (held * 7 + c) x
    w := { w with hand := handArr, held := (Array.replicate n false).set! held holding,
                  forced := (Array.replicate n false).set! held holding }
    if v.engine then
      let hv := if k == 0 then 0.0 else
        let d := hand[k]!.2 - hand[k - 1]!.2
        (d.dot d).sqrt / max DT (hand[k]!.1 - hand[k - 1]!.1)
      w := { w with handSpeed := (FloatArray.mk (Array.replicate n 0.0)).set! held hv }
    w := { w with targets := if !holding then FloatArray.empty else if v.engine then holdPoses w else holdPosesAt w v.driveSpeed }
    if v.seed then w := seedDriven w
    w := step w
    for i in [0:n] do
      if i != held then
        let vi := rd3 w.s (i * BS + 7)
        let sp := (vi.dot vi).sqrt
        peak := peak.set! i (max peak[i]! sp)
        let d := position w.s i - position start i
        far := far.set! i (max far[i]! (d.dot d).sqrt)
        if sp > 3.0 && firstLaunch.isNone then firstLaunch := some t
  let worst := (List.range n).foldl (fun a i => if far[i]! > far[a]! then i else a) (if held == 0 then 1 else 0)
  let moved := (List.range n).filter (fun i => i != held && far[i]! > 1.0) |>.length
  IO.println s!"\{\"variant\":\"{v.name}\",\"kernel\":{v.kernel},\"sleep\":{v.sleep},\"jump\":{v.jump},\"seed\":{v.seed},\"drive_mps\":{v.driveSpeed},\"ticks\":{ticks},\"neighbours_moved_over_1m\":{moved},\"worst_neighbour\":{worst},\"worst_disp_m\":{far[worst]!},\"worst_peak_mps\":{peak[worst]!},\"first_launch_tick\":{firstLaunch.getD 0}}"

/-! ## Frontier (hidama-netphysd#94): levels × 8 seeds × players and planted defects.
Written before the run. Level = (grab jump m, hand drag speed m/s). Problem = seed → grabbed cube, drag azimuth.
Hand: the jump at the grab (along the recorded live jump's direction), still 0.25 s, dragged 0.5 s at the level's
speed (azimuth, 0.3 up), still 0.5 s, released. Success = S1 ∧ S2 ∧ S3 ∧ S4:
  S1 no launch: no other cube's peak speed > hand speed + 1 m/s;
  S2 no tunnel: no other cube's centre ever within 0.15 m of the held cube's;
  S3 holds: the held cube within 0.05 m of the hand at the release;
  S4 follows (jump 0 levels): within 0.25 m of the hand from 0.3 s to the end of the drag. -/

/-- A player: how fast the held cube is driven toward the hand, given the hand's pushed speed. -/
structure Player where
  name : String
  drive : Float → Float
  seed : Bool := true
  engine : Bool := false -- Cube.holdPoses itself, given the hand's speed (drive unused)

def lcg (x : UInt64) : UInt64 := x * 6364136223846793005 + 1442695040888963407
def unit (x : UInt64) : Float := (x >>> 11).toFloat / 9007199254740992.0

def frontierRun (p : Player) (cubes : Array V3) (jumpDir : V3) (jump speed : Float) (seed : Nat) :
    IO (Bool × Bool × Bool × Bool) := do
  let n := cubes.size
  let packed := (List.range n).filter (fun i =>
    ((List.range n).filter (fun k => k != i && ((cubes[k]! - cubes[i]!).dot (cubes[k]! - cubes[i]!)).sqrt < 0.6)).length >= 2)
  let r1 := lcg (lcg (seed.toUInt64 + 7))
  let r2 := lcg r1
  let held := packed[(unit r1 * packed.length.toFloat).toUInt64.toNat % packed.length]!
  let az := unit r2 * 6.283185307179586
  let dirRaw : V3 := ⟨Float.cos az, 0.3, Float.sin az⟩
  let dir := dirRaw * (1.0 / (dirRaw.dot dirRaw).sqrt)
  let mut w := Cube.reset n 6 0 0 true
  let mut s := w.s
  for i in [0:n] do s := restBody s i cubes[i]!
  w := { w with s, sleep := true }
  let c0 := cubes[held]!
  let release := 1.25
  let mut ok1 := true
  let mut ok2 := true
  let mut ok3 := true
  let mut ok4 := true
  let mut prev := c0
  for t in [0:144] do
    let time := t.toFloat * DT
    let along := if time < 0.25 then 0.0 else if time < 0.75 then speed * (time - 0.25) else speed * 0.5
    let handP := c0 + jumpDir * jump + dir * along
    let handV := if time >= 0.25 && time < 0.75 then speed else 0.0
    let holding := time < release
    let mut handArr := FloatArray.mk (Array.replicate (n * 7) 0.0)
    if holding then
      for (c, x) in [(0, handP.x), (1, handP.y), (2, handP.z), (3, 1.0)] do handArr := handArr.set! (held * 7 + c) x
    w := { w with hand := handArr, held := (Array.replicate n false).set! held holding,
                  forced := (Array.replicate n false).set! held holding }
    if p.engine then w := { w with handSpeed := (FloatArray.mk (Array.replicate n 0.0)).set! held handV }
    w := { w with targets := if !holding then FloatArray.empty else if p.engine then holdPoses w else holdPosesAt w (p.drive handV) }
    if p.seed then w := seedDriven w
    w := step w
    let hp := position w.s held
    -- S2 swept: the held cube's path over this tick (prev → hp) against each other cube's centre.
    let seg := hp - prev
    let segLen2 := seg.dot seg
    for i in [0:n] do
      if i != held then
        let vi := rd3 w.s (i * BS + 7)
        if (vi.dot vi).sqrt > speed + 1.0 then ok1 := false
        let c := position w.s i
        let u := if segLen2 > 1.0e-12 then max 0.0 (min 1.0 ((c - prev).dot seg / segLen2)) else 0.0
        let d := c - (prev + seg * u)
        if (d.dot d).sqrt < 0.15 then ok2 := false
    prev := hp
    let lag := ((hp - handP).dot (hp - handP)).sqrt
    if t + 1 == (release / DT).toUInt64.toNat && lag > 0.05 then ok3 := false
    if jump == 0.0 && time >= 0.3 && time < 0.75 && lag > 0.25 then ok4 := false
  return (ok1, ok2, ok3, ok4)

def frontier (cubes : Array V3) (jumpDir : V3) : IO Unit := do
  let players : List Player := [
    { name := "live-100", drive := fun _ => LIGHT_SPEED },
    { name := "cap-6", drive := fun _ => 6.0 },
    { name := "cap-10", drive := fun _ => 10.0 },
    { name := "ENGINE-holdPoses", drive := fun _ => 0.0, engine := true },
    { name := "hand-1.25x-min2", drive := fun v => max (1.25 * v) 2.0 },
    { name := "hand-1.25x-min3", drive := fun v => max (1.25 * v) 3.0 },
    { name := "hand-1.25x-min4", drive := fun v => max (1.25 * v) 4.0 },
    -- planted defects: each must fail its own check
    { name := "DEFECT-frozen", drive := fun _ => 0.0 },
    { name := "DEFECT-lag-1mps", drive := fun _ => 1.0 },
    { name := "DEFECT-no-seed", drive := fun _ => LIGHT_SPEED, seed := false } ]
  for p in players do
    let mut total := 0
    let mut cells : Array String := #[]
    for jump in [0.0, 2.6] do
      for speed in [1.0, 6.0, 20.0] do
        let mut ok := 0
        let mut fails := #[0, 0, 0, 0]
        for seed in [1:9] do
          let (a, b, c, d) ← frontierRun p cubes jumpDir jump speed seed
          if a && b && c && d then ok := ok + 1
          for (k, x) in [(0, a), (1, b), (2, c), (3, d)] do if !x then fails := fails.set! k (fails[k]! + 1)
        total := total + ok
        cells := cells.push s!"\"j{jump}/v{speed}\":[{ok},{fails[0]!},{fails[1]!},{fails[2]!},{fails[3]!}]"
    IO.println s!"\{\"player\":\"{p.name}\",\"success\":{total},\"of\":48,{String.intercalate "," cells.toList}}"

def main (args : List String) : IO Unit := do
  let (cubes, held, hand) ← readReplay (args[0]?.getD "spike/drag-launch/live-drag.replay")
  let j := hand[0]!.2 - cubes[held]!
  if args[1]? == some "frontier" then
    frontier cubes (j * (1.0 / (j.dot j).sqrt))
    return
  IO.println s!"\{\"cubes\":{cubes.size},\"held\":{held},\"grab_jump_m\":{(j.dot j).sqrt},\"hand_samples\":{hand.size}}"
  for v in [
      ({ name := "live" } : Variant),
      { name := "FIXED-engine", engine := true },
      { name := "FIXED-engine-oracle", engine := true, kernel := false },
      { name := "oracle", kernel := false },
      { name := "no-jump", jump := false },
      { name := "drive-6mps", driveSpeed := 6.0 },
      { name := "no-seedDriven", seed := false },
      { name := "no-sleep", sleep := false },
      { name := "drive-10mps", driveSpeed := 10.0 },
      { name := "drive-20mps", driveSpeed := 20.0 },
      { name := "drive-40mps", driveSpeed := 40.0 },
      { name := "no-jump-drive-6mps", jump := false, driveSpeed := 6.0 } ] do
    run v cubes held hand

