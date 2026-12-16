import PlausibleWitnessDag
/-!
# hidama — witness-DAG glue over `plausible-witness-dag`

The engine specs (`Hidama.FlowRV`, `Hidama.RelEngine`) state each correctness-bearing
behaviour as a node in a witness DAG: a deterministic walk at an escalating budget, a
candidate predicate over witness indices, and the `Outcome` the node must resolve to. The
vendored library supplies the `Level`, `Readback`, `Outcome` and trace types and the default
ladder.

One ladder walk serves both checks. `Node.holds` compares its outcome with the asserted one,
so a `#guard` proves the outcome at elaboration time. `Node.run`, which the witness
executables call, takes the same walk and also checks the candidate against the readback at
every level it visits: a found witness must satisfy the candidate, and a level that resolves
to `provablyNone` must have no candidate in its window. The planted controls at the end must
fail that check.

`PlausibleWitnessDag.resolve` is not used: it discards its `certify` result, so its outcome is
the readback alone (#126).
-/
namespace Hidama.WitnessDag

open PlausibleWitnessDag

/-- Structural equality on the driver's `Outcome` (it derives `DecidableEq`, not `BEq`). -/
instance : BEq Outcome where
  beq
    | .found a, .found b => a == b
    | .provablyNone, .provablyNone => true
    | .budgetHit, .budgetHit => true
    | _, _ => false

/-- A witness-DAG node: a named behaviour, its deterministic walk, the candidate predicate
    over witness indices, and the outcome the node asserts (a `found k`, or `provablyNone`
    for a planted-false control). -/
structure Node (α : Type) [Inhabited α] where
  query     : String
  readback  : Nat → Readback α
  candidate : Level → Nat → Bool
  levels    : Array Level := ladder
  expect    : Outcome

/-- Escalate the ladder until the readback resolves; return the last readback's value, the last
    level's index and the outcome. Given a candidate, stop with the reason where it contradicts
    the readback: a found witness it rejects, or a `provablyNone` level it admits an index in. -/
def walkLadder {α : Type} [Inhabited α] (readback : Nat → Readback α) (levels : Array Level)
    (candidate? : Option (Level → Nat → Bool) := none) : Except String (α × Nat × Outcome) := do
  let mut result : α × Nat × Outcome := (default, 0, .provablyNone)
  for level in levels do
    let rb := readback level.walkSteps
    match rb.found, rb.budgetHit with
    | true, _ =>
      if let some candidate := candidate? then
        unless candidate level rb.witnessIdx do
          throw s!"L{level.idx}: the readback found {rb.witnessIdx}, which the candidate rejects"
      return (rb.value, level.idx, .found rb.witnessIdx)
    | false, false =>
      if let some candidate := candidate? then
        if let some index := (List.range level.finBound).find? (candidate level) then
          throw s!"L{level.idx}: the readback found none, but the candidate admits {index}"
      return (rb.value, level.idx, .provablyNone)
    | false, true => result := (rb.value, level.idx, .budgetHit)
  return result

/-- The walk's outcome alone. Without a candidate the walk cannot fail. -/
def resolveDet {α : Type} [Inhabited α] (readback : Nat → Readback α)
    (levels : Array Level) : Outcome :=
  match walkLadder readback levels with
  | .ok (_, _, outcome) => outcome
  | .error _ => .provablyNone

/-- A node holds iff its deterministic resolution matches the asserted outcome. -/
def Node.holds {α} [Inhabited α] (n : Node α) : Bool :=
  resolveDet n.readback n.levels == n.expect

/-- Whether the node's candidate agrees with its readback on every level the walk visits. -/
def Node.candidateAgrees {α} [Inhabited α] (n : Node α) : Bool :=
  match walkLadder n.readback n.levels (some n.candidate) with
  | .ok _ => true
  | .error _ => false

/-- Run a node for an executable: the same walk, failing where the candidate contradicts the
    readback. -/
def Node.run {α} [Inhabited α] (n : Node α) : IO (α × Nat × TraceEntry) :=
  match walkLadder n.readback n.levels (some n.candidate) with
  | .ok (value, levelIndex, outcome) =>
    pure (value, levelIndex, { query := n.query, level := levelIndex, outcome })
  | .error reason => throw <| IO.userError s!"witness '{n.query}': {reason}"

/-- Planted-false controls for the candidate check: in each, the candidate predicate contradicts the
    readback. A runner that accepts either one checks nothing beyond the readback. -/
def plantedNoneWithCandidate : Node Nat :=
  { query := "planted: readback finds none, candidate admits 3",
    readback := fun _ => { value := 0, found := false, budgetHit := false },
    candidate := fun _ index => index == 3, expect := .provablyNone }

def plantedWitnessRejected : Node Nat :=
  { query := "planted: readback finds 5, candidate rejects it",
    readback := fun _ => { value := 5, found := true, witnessIdx := 5, budgetHit := false },
    candidate := fun _ _ => false, expect := .found 5 }

def plantedControls : List (Node Nat) := [plantedNoneWithCandidate, plantedWitnessRejected]

#guard plantedControls.all (·.holds)
#guard plantedControls.all (! ·.candidateAgrees)

/-- Fails unless `Node.run` rejects every planted control. -/
def checkPlantedControls : IO Unit := do
  for node in plantedControls do
    match ← node.run.toBaseIO with
    | .error _ => IO.println s!"  rejected  <-  {node.query}"
    | .ok _ => throw <| IO.userError s!"planted control '{node.query}' was accepted"

end Hidama.WitnessDag
