import Cube.Engine

/-- The rest level of cube i in a frontier layout: 5 a tower, 6 a block, 7 a person on a chair, anything else one level. -/
def restLevel (layout count i : Nat) : Nat :=
  if layout == 7 then (Cube.CHAIR_PERSON[i]!).2.1
  else if layout == 8 then (i % 20) / 4
  else if layout == 5 then i
  else if layout == 6 then
    let side := (List.range 33).foldl (fun a k => if k * k * k <= count then k else a) 1
    i / (side * side)
  else 0

/-- bench <cubes> <layout> <ticks> [seed] [defect]: steps with no ops, then prints the step time, digest and
    the pre-registered success rule: every cube within 5 mm per level of its rest height, within 2 cm of its
    start horizontally, slower than 0.05 m/s, all finite. -/
def main (args : List String) : IO Unit := do
  let cubes := args[0]!.toNat!
  let layout := args[1]!.toNat!
  let ticks := args[2]!.toNat!
  let seed := (args[3]?.getD "0").toNat!
  let defect := (args[4]?.getD "0").toNat!
  let kernel := (args[5]?.getD "1") == "1"
  let w0 := Cube.reset cubes layout seed defect kernel
  let mut w := match args[6]? with
    | some n => if defect == 1 then w0 else { w0 with iterations := n.toNat! }
    | none => w0
  if let some b := args[7]? then w := { w with beta := b.toNat!.toFloat }
  if let some m := args[8]? then w := { w with penaltyMin := m.toNat!.toFloat }
  if (← IO.getEnv "AVBD_SLEEP") == some "1" then w := { w with sleep := true }
  -- AVBD_START=<file>: one cube per line, "px py pz qw qx qy qz vx vy vz wx wy wz" in the world frame as integers
  -- scaled by 1e9, replacing the layout (the differential suite against Jolt and MuJoCo).
  if let some path ← IO.getEnv "AVBD_START" then
    let rows := ((← IO.FS.lines path).filter (· != "")).map
      (fun l => ((l.splitOn " ").filter (· != "")).map (fun t => Float.ofInt t.toInt! / 1.0e9))
    w := { Cube.reset rows.size 0 0 defect kernel with
      sleep := w.sleep, iterations := w.iterations, beta := w.beta, penaltyMin := w.penaltyMin }
    for i in [0:rows.size] do
      let r := rows[i]!
      let o := i * Cube.BS
      let mut st := w.s
      for j in [0:13] do st := st.set! (o + j) r[j]!
      for j in [0:3] do st := st.set! (o + 27 + j) r[7 + j]!
      w := { w with s := st }
  -- AVBD_PLACE=<file>: one pose per line, "px py pz qw qx qy qz" scaled by 1e9, sent to the engine as one input
  -- buffer: a RESET of that many cubes, then a PLACE op per cube (the path netphysd's islands take).
  if let some path ← IO.getEnv "AVBD_PLACE" then
    let rows := ((← IO.FS.lines path).filter (· != "")).map
      (fun l => ((l.splitOn " ").filter (· != "")).map (fun t => Float.ofInt t.toInt! / 1.0e9))
    let op (code gid : Nat) (p : List Float) : ByteArray :=
      (p ++ List.replicate (7 - p.length) 0.0).foldl (fun (b : ByteArray) (f : Float) => Cube.pushU64 b f.toBits) (Cube.pushU32 (Cube.pushU32 ByteArray.empty code) gid)
    let mut input := Cube.pushU32 (Cube.pushU32 ByteArray.empty 0x3149504E) (rows.size + 1)
    input := input ++ op 2 0 [rows.size.toFloat, 0.0, 0.0, seed.toFloat, defect.toFloat]
    -- AVBD_PLACE_PLANT=1 sends the poses under an opcode the engine does not know: the gate's planted control.
    let placeCode := if (← IO.getEnv "AVBD_PLACE_PLANT") == some "1" then 6 else 5
    for i in [0:rows.size] do
      input := input ++ op placeCode (i + 1) rows[i]!
    let placed := Cube.tick w input
    w := { placed with sleep := w.sleep, iterations := w.iterations, beta := w.beta, penaltyMin := w.penaltyMin }
  let targetSpec ← IO.getEnv "AVBD_TARGET"
  let dragSpec ← IO.getEnv "AVBD_DRAG"
  let tracePath ← IO.getEnv "AVBD_TRACE"
  let mut trace : Array String := #[]
  let start0 := w.s
  -- AVBD_POKE_SECONDS=R: each player (20 cubes, layout 8) shoves one of its cubes at 1.5 m/s about once every R
  -- seconds, chosen by a hash of (seed, tick, player); the realistic activity for the CPK score.
  let pokeSeconds := ((← IO.getEnv "AVBD_POKE_SECONDS").getD "0").toNat!
  let players := (w.count + 19) / 20
  let mut tailNanos := 0
  let mut worstNanos := 0
  let start ← IO.monoNanosNow
  for t in [0:ticks] do
    if pokeSeconds > 0 then
      w := { w with forced := Array.replicate w.count false }
      for p in [0:players] do
        let r := Cube.splitmix ((seed.toUInt64 * 1000003 + t.toUInt64) * 1000033 + p.toUInt64)
        if (r % (pokeSeconds * 64).toUInt64) == 0 then
          let i := min (w.count - 1) (p * 20 + ((r >>> 20) % 20).toNat)
          let v : Cube.V3 := ⟨if (r >>> 40) % 2 == 0 then 1.5 else -1.5, 1.0, 0.0⟩
          w := { w with s := Cube.wr3 w.s (i * Cube.BS + Cube.VELOCITY) v, forced := w.forced.set! i true }
    -- AVBD_TARGET="x,y,z" (micrometres): cube 0 is driven to that point, unrotated, every tick (step 1's gate).
    if let some spec := targetSpec then
      let parts := (spec.splitOn ",").map (fun t => Float.ofInt t.trim.toInt! / 1.0e6)
      let mut targets := FloatArray.mk (Array.replicate (w.count * Cube.TARGET) 0.0)
      targets := Cube.wrB (Cube.wr3 (targets.set! 0 1.0) 1 ⟨parts[0]!, parts[1]!, parts[2]!⟩) 4 Cube.Basis.identity
      w := { w with targets }
    -- AVBD_DRAG="i,vx,vy,vz" (mm/s): a hand holds cube i from its start pose and moves at v (step 2's gate).
    if let some spec := dragSpec then
      let parts := (spec.splitOn ",").map (fun t => t.trim.toInt!)
      let i := parts[0]!.toNat
      let v : Cube.V3 := ⟨Float.ofInt parts[1]! / 1000.0, Float.ofInt parts[2]! / 1000.0, Float.ofInt parts[3]! / 1000.0⟩
      let o := i * Cube.BS
      let p := Cube.rd3 start0 (o + Cube.CELL) + Cube.rd3 start0 o + v * (Cube.DT * (t + 1).toFloat)
      let hand := Cube.wrB (Cube.wr3 w.hand (i * Cube.HAND) p) (i * Cube.HAND + 3) (Cube.rdB start0 (o + Cube.ROTATION))
      w := { w with hand, held := (Array.replicate w.count false).set! i true,
                    forced := (Array.replicate w.count false).set! i true }
      w := Cube.seedDriven { w with targets := Cube.holdPoses w }
    let t0 ← IO.monoNanosNow
    w := Cube.step w
    -- An effect on the result, so the compiler cannot move the pure step past the clock.
    if w.s.size == 0 then IO.eprintln "empty"
    let t1 ← IO.monoNanosNow
    if tracePath.isSome then
      for i in [0:w.count] do
        let p := Cube.position w.s i
        let q := Cube.rdB w.s (i * Cube.BS + Cube.ROTATION)
        trace := trace.push s!"{t + 1} {i} {p.x} {p.y} {p.z} {q.c0.x} {q.c0.y} {q.c0.z} {q.c1.x} {q.c1.y} {q.c1.z}"
    if 2 * t >= ticks then
      tailNanos := tailNanos + (t1 - t0)
      worstNanos := max worstNanos (t1 - t0)
  let stop ← IO.monoNanosNow
  if let some path := tracePath then IO.FS.writeFile path (String.intercalate "\n" trace.toList ++ "\n")
  IO.eprintln s!"tail ms_mean {tailNanos.toFloat / 1.0e6 / (ticks - ticks / 2).toFloat} ms_worst {worstNanos.toFloat / 1.0e6} awake_end {(w.quiet.filter (· < Cube.SLEEP_TICKS)).size}"
  -- AVBD_DUMP=<file>: start and end pose of every cube, "i px py pz" and the rotation's columns c0, c1 per line.
  if let some path ← IO.getEnv "AVBD_DUMP" then
    let line := fun (st : FloatArray) (i : Nat) =>
      let p := Cube.position st i
      let q := Cube.rdB st (i * Cube.BS + Cube.ROTATION)
      s!"{i} {p.x} {p.y} {p.z} {q.c0.x} {q.c0.y} {q.c0.z} {q.c1.x} {q.c1.y} {q.c1.z}"
    let rows := (List.range w.count).map (line start0) ++ ["end"] ++ (List.range w.count).map (line w.s)
    IO.FS.writeFile path (String.intercalate "\n" rows ++ "\n")
  let mut worstY := 0.0
  let mut worstH := 0.0
  let mut speed := 0.0
  let mut ok := true
  for i in [0:w.count] do
    let o := i * Cube.BS
    let p := Cube.position w.s i
    let p0 := Cube.position start0 i
    let v := Cube.rd3 w.s (o + Cube.VELOCITY)
    let level := restLevel layout w.count i
    let dy := (p.y - (0.1 + 0.2 * level.toFloat)).abs
    let dh := ((p.x - p0.x) * (p.x - p0.x) + (p.z - p0.z) * (p.z - p0.z)).sqrt
    let sp := (v.dot v).sqrt
    if !(dy <= 0.005 * (level + 1).toFloat) || !(dh <= 0.02) || !(sp <= 0.05) then ok := false
    if (← IO.getEnv "AVBD_WHY") == some "1" && (!(dy <= 0.005 * (level + 1).toFloat) || !(dh <= 0.02)) then
      IO.eprintln s!"cube {i} level {level} dy {dy} dh {dh} at {p.x} {p.y} {p.z}"
    worstY := max worstY dy
    worstH := max worstH dh
    speed := max speed sp
  -- The translation gate (AVBD_ORIGIN_UM = "x,y,z", Int64 micrometres like the wire): the same scene stepped at
  -- that absolute origin must match this run, relative to its origin, within a micrometre.
  let mut deviation := -1.0
  if let some spec ← IO.getEnv "AVBD_ORIGIN_UM" then
    let parts := (spec.splitOn ",").map (fun t => t.trim.toInt!)
    let originUm := (parts[0]!, parts[1]!, parts[2]!)
    -- AVBD_LOCAL=1 puts the origin in every body's local part (cells stay 0), so the first steps carry it.
    let inLocal ← IO.getEnv "AVBD_LOCAL"
    let mut wt := if inLocal == some "1" then Cube.reset cubes layout seed defect kernel else Cube.reset cubes layout seed defect kernel originUm
    if inLocal == some "1" then
      let shift : Array Float := #[originUm.1.toFloat * 1.0e-6, originUm.2.1.toFloat * 1.0e-6, originUm.2.2.toFloat * 1.0e-6]
      let mut st := wt.s
      for i in [0:wt.count + 1] do
        for slot in [0, 13, 20] do
          for k in [0:3] do
            st := st.set! (i * Cube.BS + slot + k) (st.get! (i * Cube.BS + slot + k) + shift[k]!)
      wt := { wt with s := st }
    -- AVBD_NUDGE=e moves cube 0 by 10^-e m, to measure how far the scene amplifies a last-bit difference.
    if let some e ← IO.getEnv "AVBD_NUDGE" then
      wt := { wt with s := wt.s.set! 0 (wt.s.get! 0 + Float.pow 10.0 (-(e.toNat!.toFloat))) }
    wt := match args[6]? with
      | some n => if defect == 1 then wt else { wt with iterations := n.toNat! }
      | none => wt
    for _ in [0:ticks] do
      wt := Cube.step wt
    deviation := 0.0
    for i in [0:w.count] do
      let rel := Cube.relativePosition wt.s i originUm
      let e := rel - Cube.relativePosition w.s i (0, 0, 0)
      deviation := max deviation (max e.x.abs (max e.y.abs e.z.abs))
  if deviation >= 0.0 then IO.println s!"\{\"deviation_um\":{deviation * 1.0e6}}"
  -- The frame netphysd reads: its awake count, and how many cubes carry the asleep bit.
  let frame := Cube.emit w ticks
  let frameAwake := Cube.readU32 frame 12
  let frameAsleep := (List.range w.count).foldl (fun n i => if Cube.readU32 frame (32 + 64 * i + 60) % 2 == 1 then n + 1 else n) 0
  IO.println s!"\{\"frame_awake\":{frameAwake},\"frame_asleep\":{frameAsleep}}"
  IO.println s!"\{\"engine\":\"lean-avbd\",\"cubes\":{w.count},\"layout\":{layout},\"seed\":{seed},\"defect\":{defect},\"ticks\":{ticks},\"ms_mean\":{(stop - start).toFloat / 1.0e6 / ticks.toFloat},\"contacts\":{w.contactsLastStep},\"worst_dy\":{worstY},\"worst_dh\":{worstH},\"speed_max\":{speed},\"pass\":{ok},\"digest\":\"{(Cube.digest w).toNat}\"}"
