import Hidama.System.Takeover
/-!
# hidama — the speculative chain (the minimal cluster, mechanism 2)

The owner no longer waits for each commit before its world steps again. It may hold up to
`chainDepth` staged ticks that the store has not resolved: it sends the oldest, one commit at a time,
because the guard needs the stored tick to be the commit's previous tick, and its world keeps
stepping while that commit is pending. A commit or a recognized own commit resolves the oldest
staged tick; `LEASE_CONFLICT` keeps the chain and sends the same attempt again; a fence drops the
world with its chain. So the k-th committed tick is the k-th tick the owner staged. The property holds
per owner tenure: the staged ticks of a fenced owner are discarded, and the next owner steps on from
the durable log. Equality across owners needs the next mechanism, client inputs.

Node `speculative-chain`, with gold, invariant, planted-false control and seeded fuzz:
* gold — under the chain the serialized history folds to the store; the world stages a tick while an
  earlier staged tick is unresolved; a timed-out commit that lands later is recognized and the chain
  goes on; a takeover fences an owner holding two staged ticks, which it discards.
* invariant — every property of the merged model holds under the chain, exhaustively in the chain
  scope, where an owner that re-stages a different attempt after a conflict commits a tick it did not
  stage there.
* control — the owner that re-stages: Plausible shrinks it, the replay is 1-minimal, and the
  breadth-first search gives the shortest one.
* fuzz — on the seeded corpus worlds stage ticks while an earlier staged tick is unresolved, owners
  drop staged ticks with their world, islands are still taken over, and the control commits ticks it
  did not stage there.

Node `chain-pins` pins the shortest counterexample of the owner that re-stages.
-/
namespace Hidama.System

/-- The merged model (replicas that take over, the same-attempt resend) with a chain of two staged
    ticks. -/
def chainConfig : SimConfig := { takeoverConfig with chainDepth := 2 }

/-- The planted-false chain: on `LEASE_CONFLICT` the owner drops its staged ticks and stages a
    different attempt at the in-memory tick (`recognizeAnyAttempt` differs from the resend only
    there). -/
def restagingConfig : SimConfig := { chainConfig with ownerLoop := .recognizeAnyAttempt }

/-- Enough ticks to stage two ticks, time out and send again, with one cut and one `commitUnknown`. -/
def chainScope : Budget := { ticks := 7, drops := 0, crashes := 0, cuts := 1, unknowns := 1, releases := 0 }

/-! ## Known-answer schedules -/

/-- A claims the island and stages tick 1. While that commit is pending it stages tick 2, and once
    tick 1 commits it sends tick 2 and stages tick 3. -/
def chainStepsAhead : String :=
  "[tick(A) deliver(0) deliver(0) tick(A) tick(A) deliver(0) deliver(0) tick(A) deliver(0) deliver(0)]"

/-- A stages ticks 1 and 2, and its wait for tick 1 times out. Tick 1 lands later; A sends it again,
    recognizes its own commit, and commits tick 2 as staged. -/
def chainConflict : String :=
  "[tick(A) deliver(0) deliver(0) tick(A) tick(A) tick(A) deliver(0) tick(A) tick(A) deliver(1) deliver(1) deliver(0)]"

/-- A commits tick 1, then stages ticks 2 and 3. B takes the island over while tick 2 is pending, so
    tick 2 conflicts, A is fenced when it sends it again, and A discards both staged ticks. -/
def chainFenced : String :=
  "[tick(A) deliver(0) deliver(0) tick(A) deliver(0) deliver(0) tick(A) tick(A) tick(B) tick(B) tick(B) deliver(1) deliver(0) deliver(0) deliver(0) tick(A)]"

/-! ## Staging in a recorded run -/

/-- A tick a recorded run's world staged: the step (from 1), the node, the tick, the payload, and
    how many of the node's staged ticks were unresolved when it staged it. -/
structure Staging where
  step       : Nat
  node       : Nat
  tick       : Nat
  payload    : Payload
  unresolved : Nat
  deriving DecidableEq, Repr

def stagings (run : SimState) : List Staging := Id.run do
  let mut step := 0
  let mut found : Array Staging := #[]
  for event in run.trace do
    match event with
    | .step _ => step := step + 1
    | .stage node tick payload unresolved => found := found.push { step, node, tick, payload, unresolved }
    | _ => pure ()
  return found.toList

/-- Staged ticks that were not committed when their world dropped, per drop: a tenure's stagings
    less its applied tick commits. A late commit of a crashed owner can still land. -/
def discardedAtDrops (run : SimState) : List Nat := Id.run do
  let adjust (counts : List (Nat × Nat)) (node : Nat) (change : Nat → Nat) : List (Nat × Nat) :=
    (node, change ((counts.lookup node).getD 0)) :: counts.filter (·.1 != node)
  let mut stagedBy : List (Nat × Nat) := []
  let mut ticks : List ((Nat × Nat) × Bool) := []
  let mut drops : Array Nat := #[]
  for event in run.trace do
    match event with
    | .begin node sequence request _ => ticks := ((node, sequence), isTickCommit request) :: ticks
    | .stage node .. => stagedBy := adjust stagedBy node (· + 1)
    | .commit node sequence .applied _ _ =>
      if (ticks.lookup (node, sequence)).getD false then stagedBy := adjust stagedBy node (· - 1)
    | .world node true _ _ => stagedBy := adjust stagedBy node fun _ => 0
    | .world node false _ _ =>
      drops := drops.push ((stagedBy.lookup node).getD 0)
      stagedBy := adjust stagedBy node fun _ => 0
    | _ => pure ()
  return drops.toList

def loggedPayloads (run : SimState) : List Payload := run.log.map (·.payload)

def payloadOf (node turn : Nat) : Payload := { node, turn }

/-! ## speculative-chain -/

def speculativeChainNode (restagedVerdict : Verdict) : SysNode :=
  { name := "speculative-chain", deps := ["fenced-takeover"],
    gold := { label := "gold: under the chain the serialized history folds to the store; the world stages a tick while an earlier staged tick is unresolved; a timed-out commit that lands later is recognized and the chain goes on; a takeover fences an owner holding two staged ticks, which it discards", run := do
      let verdict ← checkSeeded scheduleInstances scheduleSize fun (s : Sched) =>
        chainConfig.historyGold (chainConfig.run s.steps)
      let summary ← expectHolds verdict (countWhere scheduleCorpus fun steps =>
        !chainConfig.historyGold (chainConfig.run steps)) scheduleCorpus.length
      let ahead ← parsePinned chainStepsAhead
      let aheadRun := recorded chainConfig ahead.steps
      let expected : List Staging := [
        { step := 4, node := 1, tick := 1, payload := payloadOf 1 1, unresolved := 0 },
        { step := 5, node := 1, tick := 2, payload := payloadOf 1 2, unresolved := 1 },
        { step := 8, node := 1, tick := 3, payload := payloadOf 1 3, unresolved := 1 }]
      require (stagings aheadRun == expected)
        s!"the world does not stage tick 2 while tick 1's commit is pending and tick 3 before tick 2 has committed: {repr (stagings aheadRun)}"
      require (loggedPayloads aheadRun == [payloadOf 1 1, payloadOf 1 2] && aheadRun.safe)
        s!"ticks 1 and 2 do not commit as staged: {repr (loggedPayloads aheadRun)}"
      let conflict ← parsePinned chainConflict
      let conflictRun := chainConfig.run conflict.steps
      let owner := conflictRun.node 0
      require (loggedPayloads conflictRun == [payloadOf 1 1, payloadOf 1 2] &&
          owner.applied == [payloadOf 1 1, payloadOf 1 2, payloadOf 1 3] && conflictRun.safe)
        s!"after the timeout the chain does not go on as staged: log {repr (loggedPayloads conflictRun)}, world {repr owner.applied}"
      require (restagingConfig.run conflict.steps).restaged
        "the owner that re-stages commits the conflict schedule as staged"
      let fenced ← parsePinned chainFenced
      let beforeFence := chainConfig.run (fenced.steps.take (fenced.steps.length - 1))
      let fencedRun := chainConfig.run fenced.steps
      require ((beforeFence.node 0).applied.length == (loggedPayloads beforeFence).length + 2)
        s!"A does not hold two staged ticks when it is fenced: world {repr (beforeFence.node 0).applied}, log {repr (loggedPayloads beforeFence)}"
      require (!(fencedRun.node 0).worldUp && fencedRun.verdicts.any (fun v => v.node == 1 && v.fenced && !v.leaseHeld) &&
          (fencedRun.node 1).applied == loggedPayloads fencedRun && fencedRun.safe)
        "the takeover does not fence A, or B's world is not the durable log"
      pure s!"{summary}; the world stages tick 2 while tick 1's commit is pending and tick 3 before tick 2 has committed, the timed-out tick 1 is recognized and tick 2 commits as staged, and the fenced owner discards two staged ticks" },
    invariant := { label := "invariant: under the chain, at most one writer per island epoch, each belief matches the log, the owner's world is the log and its unresolved staged ticks, and no fence is false", run := do
      let verdict ← checkSeeded scheduleInstances scheduleSize (safeUnder chainConfig)
      let summary ← expectHolds verdict (countWhere scheduleCorpus fun steps => !(chainConfig.run steps).safe)
        scheduleCorpus.length
      let search ← searchClean chainConfig "chain scope" chainScope "an owner that re-stages after a conflict"
        restagingConfig (·.restaged)
      pure s!"{summary}; {search}" },
    controls := [
      violationControl "control: an owner that re-stages a different attempt after a conflict commits a tick it did not stage there"
        restagingConfig (·.restaged) "chain scope" chainScope restagedVerdict chainConfig
        fun s => !(restagingConfig.run s.steps).restaged],
    fuzz := { label := "fuzz: on the seeded corpus worlds stage ticks while an earlier staged tick is unresolved, owners drop staged ticks with their world, islands are still taken over, and the control commits ticks it did not stage there", run := do
      let runs := scheduleCorpus.map (recorded chainConfig)
      require (runs.all (·.safe)) "a seeded schedule is unsafe under the chain"
      let staged := runs.flatMap stagings
      let stagedAhead := countWhere staged (·.unresolved > 0)
      let drops := runs.flatMap discardedAtDrops
      let discarding := countWhere drops (· > 0)
      let mostDiscarded := drops.foldl max 0
      let takeovers := countWhere (runs.flatMap (takeoverOutcomes chainConfig)) (·.committed)
      let restaged := countWhere scheduleCorpus fun steps => (restagingConfig.run steps).restaged
      require (stagedAhead > 0) "no world staged a tick while an earlier staged tick was unresolved"
      require (discarding > 0) "no world dropped with staged ticks"
      require (takeovers > 0) "no island was taken over under the chain"
      require (restaged > 0) "the owner that re-stages never committed a tick it did not stage there"
      require (mostDiscarded ≤ chainConfig.chainDepth)
        s!"a world dropped {mostDiscarded} staged ticks, more than the chain depth"
      pure s!"{scheduleCorpus.length} schedules, {staged.length} ticks staged, {stagedAhead} while an earlier staged tick was unresolved; {drops.length} worlds dropped, {discarding} with staged ticks (at most {mostDiscarded}); {takeovers} takeovers committed; the control commits a tick it did not stage there on {restaged}" } }

/-! ## chain-pins -/

/-- The shortest counterexample of the owner that re-stages, from the breadth-first search of the
    chain scope; Plausible's shrink at seed 0x5EED is the same 8 steps. A stages ticks 1 and 2, and
    its wait for tick 1 times out. It drops both and stages a different tick 1, which commits, so
    the first committed tick is not the first tick A staged. -/
def pinnedRestaging : String :=
  "[tick(A) deliver(0) deliver(0) tick(A) tick(A) tick(A) tick(A) deliver(1)]"

def chainPins : List Pin := [
  { name := "owner that re-stages after a conflict", config := restagingConfig, violated := (·.restaged),
    schedule := pinnedRestaging, correct := chainConfig }]

def chainPinsNode : SysNode := pinsNode "chain-pins" ["speculative-chain"] chainPins

end Hidama.System
