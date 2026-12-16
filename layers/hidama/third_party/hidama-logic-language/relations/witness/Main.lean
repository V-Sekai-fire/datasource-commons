-- SPDX-License-Identifier: Apache-2.0
import PlausibleWitnessDag
import RelationsWitness.Run
/-!
# relations_witness

`relations_witness differential <build>`: for each family, plausible-witness-dag looks for a
*witness*, a seed whose program makes the two pipelines print different answers. Each rung of the ladder is a size
of the family; plausible samples seeds in `Fin 256` at that size, and the read-back walks seeds 0-7 there. A rung
where some run did not finish is a budget hit and the search climbs; one where all eight finished and agreed is
`provablyNone`. Exit 1 when any family has a witness.

`relations_witness frontier <build> [kernel] [vkrc]`: frontier learning. Each (family, size) is a
level with eight seeds; success, fixed before the run, is that both pipelines finish within the time limit and print
the same answers. Prints each level's successes, regret `1[s>=1] - s/8`, and the mean time, memory, steps and heap of
the kernel natively and on FlowRV, then the planted lanes: each planted build must be found (its answers differ from
the unplanted FlowRV run's) on every seed of a level.
-/
open PlausibleWitnessDag RelationsWitness

initialize toolsRef : IO.Ref Tools ← IO.mkRef default
initialize hitsRef : IO.Ref (Array (Nat × Nat)) ← IO.mkRef #[]

def differsIO (fam : Family) (size seed : Nat) : IO Bool := do
  let r ← runOne (← toolsRef.get) none fam size seed
  let d := !r.rejected && r.finished && !r.same
  if d then hitsRef.modify (·.push (size, seed))
  return d

unsafe def differsImpl (fam : Family) (size seed : Nat) : Bool :=
  match unsafeIO (differsIO fam size seed) with
  | .ok b => b
  | .error e => panic! s!"relations_witness: {e}"

/-- Whether the pipelines disagree on this program: plausible's candidate predicate. -/
@[implemented_by differsImpl] opaque differs (fam : Family) (size seed : Nat) : Bool

/-- The ladder: rung `i` of a family is its `i`-th size; the walk budget is the rung itself. -/
def levelsOf (fam : Family) : Array Level :=
  (List.range (min 3 fam.sizes.size)).toArray.map fun i => { idx := i, walkSteps := i, finBound := 256, numInst := 4 }

/-- The deterministic walk of one rung: seeds 0-7 at the rung's size, and any witness plausible met there. -/
def walkIO (fam : Family) (rung : Nat) : IO (Readback String) := do
  let size := fam.sizes[rung]!
  let t ← toolsRef.get
  let tasks ← (List.range 8).mapM fun seed => IO.asTask (runOne t (some seed) fam size seed)
  let mut budget := false
  let mut found : Option Nat := none
  for (seed, task) in (List.range 8).zip tasks do
    match task.get with
    | .ok r =>
      if !r.rejected && !r.finished then budget := true
      if !r.rejected && r.finished && !r.same && found.isNone then found := some seed
    | .error e => throw e
  if found.isNone then
    found := ((← hitsRef.get).find? (·.1 == size)).map (·.2)
  match found with
  | some seed => return { value := s!"{fam.name} size {size} seed {seed}", found := true, witnessIdx := seed, budgetHit := false }
  -- Below the top rung, larger programs are still unwalked: a budget hit, so the ladder climbs.
  | none => return { value := s!"{fam.name} size {size}", found := false, budgetHit := budget || rung + 1 < (levelsOf fam).size }

instance : Inhabited (Readback String) := ⟨{ value := "", found := false, budgetHit := true }⟩

unsafe def walkImpl (fam : Family) (rung : Nat) : Readback String :=
  match unsafeIO (walkIO fam rung) with
  | .ok r => r
  | .error e => panic! s!"relations_witness: {e}"

@[implemented_by walkImpl] opaque walk (fam : Family) (rung : Nat) : Readback String

def differential : IO UInt32 := do
  let mut witnesses := 0
  for fam in Family.all do
    hitsRef.set #[]
    let (value, lvl, trace) ← resolve s!"the pipelines differ on {fam.name}"
      (fun lvl seed => differs fam fam.sizes[lvl.idx]! seed) (walk fam) (levelsOf fam)
    IO.println s!"{fam.name}: L{lvl} {repr trace.outcome} ({value})"
    if let .found _ := trace.outcome then witnesses := witnesses + 1
  IO.println s!"relations_witness: {witnesses} famil{if witnesses == 1 then "y" else "ies"} with a witness"
  return if witnesses == 0 then 0 else 1

def mean (xs : List Nat) : Nat := if xs.isEmpty then 0 else xs.foldl (· + ·) 0 / xs.length

def level (t : Tools) (fam : Family) (size : Nat) : IO (List Run) := do
  let tasks ← (List.range 8).mapM fun seed => IO.asTask (runOne t (some seed) fam size seed)
  return tasks.map fun task => match task.get with | .ok r => r | .error _ => {}

def frontier (t : Tools) (plants : List (String × Tools)) (fams : Array Family) : IO UInt32 := do
  IO.println "| family | size | success | regret | native ms | FlowRV ms | kernel KB | reference KB | steps | heap words |"
  IO.println "|---|---|---|---|---|---|---|---|---|---|"
  let mut frontierCells := 0
  let mut successes := 0
  let mut cells := 0
  for fam in fams do
    for size in fam.sizes do
      let rs ← level t fam size
      let ok := rs.filter fun r => !r.rejected && r.finished && r.same
      let s := ok.length
      let regret : Float := (if s ≥ 1 then 1.0 else 0.0) - s.toFloat / 8.0
      if regret > 0.0 then frontierCells := frontierCells + 1
      successes := successes + s
      cells := cells + 1
      let fin := rs.filter (·.finished)
      IO.println s!"| {fam.name} | {size} | {s}/8 | {regret} | {mean (fin.map (·.kernelMs))} | {mean (fin.map (·.refMs))} | {mean (fin.map (·.kernelKb))} | {mean (fin.map (·.refKb))} | {mean (fin.map (·.steps))} | {mean (fin.map (·.heapWords))} |"
  IO.println s!"\nfrontier success: {successes}/{cells * 8}; frontier cells (regret > 0): {frontierCells}"
  for (name, pt) in plants do
    let mut lane := #[]
    for fam in fams do
      let size := fam.sizes[0]!
      let rs ← level pt fam size
      let found := (rs.filter fun r => !r.rejected && r.finished && !r.same).length
      lane := lane.push s!"{fam.name} {found}/8"
    IO.println s!"planted {name}: {", ".intercalate lane.toList}"
  return 0

def main (args : List String) : IO UInt32 := do
  match args with
  | "differential" :: build :: _ =>
    toolsRef.set { build }
    differential
  | "frontier" :: build :: rest =>
    let t : Tools := { build, kernel := rest.getD 0 "", vkrc := rest.getD 1 "", timeoutS := 10 }
    let plants := [
      ("mplus without its swap", { t with kernel := build ++ "/vkr_native_noswap" }),
      ("no tabling", { t with vkrc := build ++ "/vkrc_untabled" }),
      ("an empty flow/case succeeds", { t with vkrc := build ++ "/vkrc_noguard" })]
    frontier t plants Family.all
  | ["show", fam, size, seed] =>
    match Family.all.find? (·.name == fam) with
    | some f => IO.print (program f size.toNat! seed.toNat!); return 0
    | none => IO.eprintln s!"no family {fam}"; return 2
  | _ =>
    IO.eprintln "usage: relations_witness differential|frontier <build-dir> [kernel] [vkrc]"
    return 2
