import Hidama.System.Chain
/-!
# hidama — client inputs (the minimal cluster, mechanism 3)

A client input is its own transaction, not a lease op. It reads the island's committed tick `c` and
writes `input(island, c + D, client, seq)`, its due tick a fixed delay `D` past the tick it read.
Because `begin` tracks the `state` read, a tick that lands between the input's read and its commit
invalidates its read set, so the input conflicts and is refused — that is how "an input not durable
by its due tick is refused" is enforced, by the store, not by the owner. The owner begins the input
on the client's behalf and holds it to apply at its due tick; the correct owner applies a held input
only once it has read the commit back as durable, so a failover owner replaying the durable log
applies the same inputs and the two worlds agree. The applied input's `(client, seq)` rides in the
tick's payload, which closes the cross-owner equality #155 left for this mechanism.

Node `client-inputs`, with gold, invariant, planted-false control and seeded fuzz:
* gold — the serialized history folds to the store (the input relation is invisible to the lease
  fold); a durable input is applied at its due tick and logged; an input that a tick overtakes before
  it commits conflicts and is refused, so the owner applies nothing.
* invariant — every property holds under inputs, exhaustively in the input scope, where an owner that
  applies an uncommitted input commits a tick referencing an input not in the durable log.
* control — that owner: the breadth-first search gives the shortest counterexample, and the replay is
  1-minimal.
* fuzz — on the seeded corpus inputs are begun, committed, applied at their due ticks and refused when
  a tick overtakes them, and the control commits a tick referencing a non-durable input.
-/
namespace Hidama.System

open Hidama.RelEngine (Fact)

/-- The fixed delay from the committed tick an input reads to the tick it is due at. Larger than the
    chain depth (1 here), so the owner knows every input due at a tick before it commits that tick. -/
def inputDelayValue : Nat := 2

/-- The merged owner-loop model (the same-attempt resend) with the input relation and a delay of
    `inputDelayValue`. No replicas: the input property is about one owner applying durable inputs. -/
def inputConfig : SimConfig :=
  { resendConfig with program := inputProgram inputDelayValue, inputDelay := inputDelayValue, ttl := 4 }

/-- The planted-false input owner: it applies a held input as soon as it began the input transaction,
    before it has read the commit back as durable. -/
def uncommittedInputConfig : SimConfig := { inputConfig with applyUncommittedInput := true }

/-- Enough ticks to claim, reach a due tick and overtake an input, with one input and one
    `commitUnknown`. -/
def inputScope : Budget :=
  { ticks := 5, drops := 0, crashes := 0, cuts := 0, unknowns := 1, releases := 0, inputs := 1 }

/-! ## Known-answer schedules -/

/-- A claims the island; a client input is begun, commits, and the owner applies it at its due tick
    (tick 2 = the committed tick 0 it read plus the delay 2). -/
def inputApplied : String :=
  "[tick(A) deliver(0) deliver(0) input(1) deliver(0) tick(A) deliver(0) deliver(0) tick(A) deliver(0) deliver(0)]"

/-- A begins an input (reading committed tick 0, due tick 2), then commits tick 1 before the input's
    own commit is delivered, so the input conflicts on its stale `state` read and is refused. The
    owner holds nothing to apply. -/
def inputRefused : String :=
  "[tick(A) deliver(0) deliver(0) input(1) tick(A) deliver(1) deliver(0) deliver(0) tick(A) deliver(0) deliver(0)]"

/-! ## Inputs in a recorded run -/

/-- Each input transaction a recorded run began, with whether it committed and whether it conflicted. -/
def inputOutcomes (run : SimState) : List (Bool × Bool) := Id.run do
  let mut found : Array ((Nat × Nat) × (Bool × Bool)) := #[]
  for event in run.trace do
    match event with
    | .begin node seq request _ => if isInput request then found := found.push ((node, seq), (false, false))
    | .commit node seq stored _ _ =>
      found := found.map fun (key, outcome) =>
        if key == (node, seq) then (key, (stored == .applied, stored == .conflict)) else (key, outcome)
    | _ => pure ()
  return found.toList.map (·.2)

/-- The client inputs a run's committed ticks applied, each with the tick it was applied at. -/
def appliedInputs (run : SimState) : List ((Nat × Nat) × Nat) :=
  run.log.filterMap fun e => e.payload.input.map (·, e.tick)

/-! ## The seeded corpus with inputs -/

/-- The corpus weight table with client inputs; its own table, never the shared `stepKinds`, so the
    other nodes' seeded corpora and Plausible shrinks are untouched. -/
def inputStepKinds : List (Nat × (Nat → Step)) := [
  (26, fun a => .tick (a % 2)),
  (34, fun a => .deliver (a % 4)),
  (3, fun a => .drop (a % 4)),
  (2, fun a => .crash (a % 2)),
  (2, fun a => .recover (a % 2)),
  (2, fun a => .cut (a % 2)),
  (2, fun a => .heal (a % 2)),
  (3, fun a => .unknown (a % 4) (a / 4 % 2 == 0)),
  (4, fun a => .release (a % 2)),
  (12, fun _ => .input 1) ]

def inputWeightTotal : Nat := (inputStepKinds.map (·.1)).sum

def seededInputSchedule (length : Nat) (seed : UInt64) : List Step :=
  (lcgDraws length seed).map fun draw => pickStep (draw / 16 % inputWeightTotal) (draw % 16) inputStepKinds

def inputCorpus : List (List Step) := corpusSeeds.map (seededInputSchedule corpusLength)

/-! ## client-inputs -/

def clientInputsNode : SysNode :=
  { name := "client-inputs", deps := ["fenced-takeover"],
    gold := { label := "gold: the serialized history folds to the store under client inputs; a durable input is applied at its due tick and logged; an input a tick overtakes conflicts and is refused", run := do
      require (inputCorpus.all fun steps => inputConfig.historyGold (inputConfig.run steps))
        "a seeded input schedule's history does not fold to the store"
      let applied ← parsePinned inputApplied
      let appliedRun := recorded inputConfig applied.steps
      require (appliedInputs appliedRun == [((1, 1), 2)])
        s!"the durable input is not applied at its due tick 2: {repr (appliedInputs appliedRun)}; inputLog {repr appliedRun.inputLog}"
      require (appliedRun.inputLog == [{ node := 1, seq := 1, due := 2 }] && appliedRun.safe)
        s!"the applied input is not the durable one, or the run is unsafe: {repr appliedRun.inputLog}"
      let refused ← parsePinned inputRefused
      let refusedRun := recorded inputConfig refused.steps
      require (inputOutcomes refusedRun == [(false, true)])
        s!"the overtaken input is not refused: {repr (inputOutcomes refusedRun)}"
      require (refusedRun.inputLog.isEmpty && appliedInputs refusedRun == [] && refusedRun.safe)
        s!"the refused input leaked into the log or was applied: inputLog {repr refusedRun.inputLog}, applied {repr (appliedInputs refusedRun)}"
      pure s!"{inputCorpus.length} input schedules fold to the store; the durable input is applied at tick 2 and logged, and the overtaken input is refused" },
    invariant := { label := "invariant: under client inputs, every committed tick applies only durable inputs, and the other properties hold", run := do
      require (inputCorpus.all fun steps => (inputConfig.run steps).safe) "a seeded input schedule is unsafe"
      let search ← searchClean inputConfig "input scope" inputScope "an owner that applies an uncommitted input"
        uncommittedInputConfig (·.undurableInput)
      pure s!"seeded corpus clean ({inputCorpus.length}); {search}" },
    controls := [
      { label := "control: an owner that applies an uncommitted input commits a tick that references a non-durable input", run := do
          match (breadthFirst uncommittedInputConfig (·.undurableInput) inputScope searchLimit).found with
          | none => throw <| IO.userError "the uncommitted-input control was not caught in the input scope"
          | some path =>
            let found : Sched := { steps := path }
            validateViolation uncommittedInputConfig (·.undurableInput) found (Sched.render found) inputConfig
            pure s!"caught, {path.length} steps, 1-minimal: {Sched.render found}" } ],
    fuzz := { label := "fuzz: on the seeded corpus inputs are begun, committed, applied at their due ticks and refused when a tick overtakes them, and the control references a non-durable input", run := do
      let runs := inputCorpus.map (recorded inputConfig)
      require (runs.all (·.safe)) "a seeded input schedule is unsafe under client inputs"
      let outcomes := runs.flatMap inputOutcomes
      let begun := outcomes.length
      let committed := countWhere outcomes (·.1)
      let refused := countWhere outcomes (·.2)
      let applied := runs.foldl (fun total run => total + (appliedInputs run).length) 0
      let control := countWhere inputCorpus fun steps => (uncommittedInputConfig.run steps).undurableInput
      require (begun > 0) "no input was begun on the corpus"
      require (committed > 0) "no input committed on the corpus"
      require (refused > 0) "no input was refused by a tick that overtook it"
      require (applied > 0) "no durable input was applied at its due tick"
      require (control > 0) "the control never referenced a non-durable input"
      pure s!"{inputCorpus.length} schedules, {begun} inputs begun, {committed} committed, {refused} refused; {applied} durable inputs applied at their due ticks; the control references a non-durable input on {control}" } }

/-! ## input-pins -/

/-- The shortest counterexample of the owner that applies an uncommitted input, from the breadth-first
    search of the input scope. A claims the island and begins an input due at tick 2; A commits tick 1
    before the input's own commit is delivered, so the input conflicts and is not durable; the control
    applies it at tick 2 anyway, so the committed tick 2 references an input not in the durable log. -/
def pinnedUncommittedInput : String :=
  "[tick(A) deliver(0) deliver(0) tick(A) input(1) deliver(0) deliver(1) tick(A) deliver(1)]"

def inputPins : List Pin := [
  { name := "owner that applies an uncommitted input", config := uncommittedInputConfig,
    violated := (·.undurableInput), schedule := pinnedUncommittedInput, correct := inputConfig }]

def inputPinsNode : SysNode := pinsNode "input-pins" ["client-inputs"] inputPins

end Hidama.System
