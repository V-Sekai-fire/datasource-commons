import Hidama.System.ReplicaBootstrap
/-!
# hidama — held entities across replica bootstrap (the minimal cluster, mechanism 5)

A client that holds an entity sends the owner a GRAB, then pushes of its hand only when the shared
prediction would miss, or at least every `KEYFRAME_TICKS` (16), so pushes are sparse in ticks. Between
pushes the owner dead-reckons the hand as the page's `HeldCubePrediction` does, and as the world
guest's `NetphysHandTrack` does in netphysd: the GRAB starts the hand at its pose, at rest, and each
push corrects it by the gap since the last one (`HandTrack.grabCommitted`, `HandTrack.correct`). That
predictor state, and the hold table that names the held entities, are not in the poses.

The world is split into the poses (a digest of the payloads applied, not the op history) and the
predictor state, and a checkpoint copies both; the op log stays the tick window. A new replica
bootstraps from the latest checkpoint with the owner's predictor state at its tick, so it
dead-reckons each held entity as the owner does, however long ago the hand last pushed.
`replicaPredictsLikeOwner` (part of `safe`) checks it after each sync and each take of the island.
A hold is never released and never expires here: once grabbed, an entity stays held.

Node `replica-prediction`, with gold, invariant, planted-false control and seeded fuzz:
* gold — `correct` follows the page's gap rule; a hand that pushes and then stays still across the
  checkpoints: the replica that bootstraps after it predicts the entity as the owner does, and so does
  the node that takes the island over from there.
* invariant — every property holds, exhaustively in the prediction scope (a bootstrap from the
  checkpoint after a GRAB and a push, and a takeover after it), where a checkpoint with the poses only
  (fork `leaseAdoptCheckpoint` today) loses the hold a new replica needs.
* control — that checkpoint: Plausible shrinks it, the replay is 1-minimal, and the breadth-first
  search gives the shortest one.
* fuzz — on a seeded corpus with GRABs and pushes, replicas bootstrap held entities' predictions from
  checkpoints, nodes take the island over while entities are held, and the control mispredicts.

Node `replica-prediction-pins` pins the shortest counterexample of the checkpoint with the poses only.
-/
namespace Hidama.System

/-- The planted-false checkpoint: the poses only, as fork `leaseAdoptCheckpoint` writes the cube
    transforms and the digest today. -/
def posesOnlyConfig : SimConfig := { replicaBootstrapConfig with checkpointPosesOnly := true }

/-- Enough ticks for a claim, a GRAB's tick, the checkpoint after it and three reads of a replica, which
    then takes the island over, with two hold ops (a GRAB and a push). -/
def predictionScope : Budget :=
  { ticks := 6, drops := 0, crashes := 0, cuts := 0, unknowns := 0, releases := 0, hands := 2 }

/-! ## Schedules with held entities -/

/-- The corpus weight table with GRABs and pushes of entities 1 and 2; its own table, never the shared
    `stepKinds`, so the other nodes' seeded corpora and Plausible shrinks are untouched. -/
def handStepKinds : List (Nat × (Nat → Step)) := stepKinds ++ [
  (4, fun a => .grab (a % 2 + 1)),
  (8, fun a => .push (a % 2 + 1)) ]

def handCorpus : List (List Step) := corpusSeeds.map (seededScheduleFrom handStepKinds corpusLength)

/-- A schedule drawn from `handStepKinds`, for Plausible: the tokens and shrinks of `Sched`. -/
structure HandSched where
  steps : List Step

instance : Repr HandSched where
  reprPrec s _ := .text (Sched.render { steps := s.steps })

instance : Plausible.Shrinkable HandSched where
  shrink s := (Plausible.Shrinkable.shrink ({ steps := s.steps } : Sched)).map fun shrunk => { steps := shrunk.steps }

instance : Plausible.Arbitrary HandSched where
  arbitrary := do pure { steps := ← Plausible.Gen.listOf (stepGenFrom handStepKinds) }

/-! ## Known-answer schedules -/

/-- A claims the island; the GRAB of entity 1 lands at tick 1 and pushes at ticks 2, 4 and 5 (gaps 1, 2
    and 1). The hand stays still while A commits ticks 6 to 8, and the checkpoint at tick 8 leaves
    only tick 8's op in the log. B reads tick 8 as a new replica and bootstraps from that checkpoint. -/
def stillHandSteps : String :=
  "tick(A) deliver(0) deliver(0) grab(1) tick(A) deliver(0) deliver(0) push(1) tick(A) deliver(0) deliver(0) tick(A) deliver(0) deliver(0) push(1) tick(A) deliver(0) deliver(0) push(1) tick(A) deliver(0) deliver(0) tick(A) deliver(0) deliver(0) tick(A) deliver(0) deliver(0) tick(A) deliver(0) deliver(0) tick(B)"

def stillHand : String := s!"[{stillHandSteps}]"

/-- `stillHand`, then A stops: B's next two reads see tick 8 unchanged, and B takes the island over. -/
def stillHandTakeover : String := s!"[{stillHandSteps} tick(B) tick(B) deliver(0) deliver(0)]"

/-- Entity 1's hand at tick 8 of `stillHand`: corrected at tick 5 by the third push (value 4), with the
    velocity samples of the pushes at ticks 2, 4 and 5 (values 2, 3 and 4). -/
def stillHandTrack : HandTrack := { correctedTick := 5, base := 4, velocitySamples := [2, 3, 4] }

/-! ## Predictions in a recorded run -/

/-- A node's prediction check in a recorded run. -/
structure Prediction where
  node      : Nat
  tick      : Nat
  holds     : Holds
  restarted : Bool
  matched   : Bool
  deriving DecidableEq, Repr

def predictions (run : SimState) : List Prediction :=
  run.trace.toList.filterMap fun event =>
    match event with
    | .predict node tick holds restarted matched => some { node, tick, holds, restarted, matched }
    | _ => none

/-- The checks a recorded run makes after a replica's sync, each with that sync: each comes right after
    its sync. -/
def syncPredictions (run : SimState) : List (ReplicaSync × Prediction) := Id.run do
  let mut synced : Option ReplicaSync := none
  let mut found : Array (ReplicaSync × Prediction) := #[]
  for event in run.trace do
    match event with
    | .sync node base reached committed restarted diverged =>
      synced := some { node, base, reached, committed, restarted, diverged }
    | .predict node tick holds restarted matched =>
      if let some sync := synced then
        if sync.node == node then found := found.push (sync, { node, tick, holds, restarted, matched })
      synced := none
    | _ => synced := none
  return found.toList

/-- The checks a recorded run makes when a node takes the island: each comes right after the take. -/
def takePredictions (run : SimState) : List Prediction := Id.run do
  let mut taken : Option Nat := none
  let mut found : Array Prediction := #[]
  for event in run.trace do
    match event with
    | .world node true _ _ => taken := some node
    | .predict node tick holds restarted matched =>
      if taken == some node then found := found.push { node, tick, holds, restarted, matched }
      taken := none
    | _ => taken := none
  return found.toList

/-! ## replica-prediction -/

def replicaPredictionNode (posesOnlyVerdict : Verdict) : SysNode :=
  { name := "replica-prediction", deps := ["replica-bootstrap"],
    gold := { label := "gold: correct follows the page's gap rule; after a hand pushes and stays still across the checkpoints, a new replica bootstraps the owner's prediction from the checkpoint, and a takeover keeps it", run := do
      let track : HandTrack := { correctedTick := 5, base := 9, velocitySamples := [1, 2, 3] }
      require (HandTrack.grabCommitted 4 8 == { correctedTick := 4, base := 8, velocitySamples := [0, 0, 0] })
        s!"a GRAB does not start the hand at its pose with every sample at rest: {repr (HandTrack.grabCommitted 4 8)}"
      let gaps := [5, 6, 7, 9].map fun tick => (track.correct tick 7).velocitySamples
      require (gaps == [[1, 2, 7], [2, 3, 7], [3, 3, 7], [3, 3, 7]] && track.correct 6 7 == { correctedTick := 6, base := 7, velocitySamples := [2, 3, 7] })
        s!"correct does not replace the newest sample at gap 0, shift by one at gap 1 and give [newest, newest, new] from gap 2: {gaps}"
      let still ← parsePinned stillHand
      let stillRun := recorded replicaBootstrapConfig still.steps
      require ((predictions stillRun).filter (·.node == 2) ==
          [{ node := 2, tick := 8, holds := [(1, stillHandTrack)], restarted := true, matched := true }] && stillRun.safe)
        s!"B does not bootstrap entity 1's prediction from the checkpoint at tick 8: {repr ((predictions stillRun).filter (·.node == 2))}"
      let posesOnlyRun := recorded posesOnlyConfig still.steps
      require (((predictions posesOnlyRun).filter (·.node == 2)).map (·.matched) == [false] && posesOnlyRun.mispredicted)
        "the poses-only checkpoint predicts entity 1 as the owner does"
      let takeover ← parsePinned stillHandTakeover
      let takeoverRun := recorded replicaBootstrapConfig takeover.steps
      require (takePredictions takeoverRun ==
          [{ node := 2, tick := 8, holds := [(1, stillHandTrack)], restarted := false, matched := true }] && takeoverRun.safe)
        s!"B does not keep entity 1's prediction when it takes the island over: {repr (takePredictions takeoverRun)}"
      pure s!"correct replaces, shifts by one and carries the newest as the page does; B bootstraps entity 1 at tick 8 as {repr stillHandTrack} from the checkpoint and keeps it when it takes the island over; the poses-only checkpoint loses it" },
    invariant := { label := "invariant: with held entities, after each sync and each take of the island a node predicts each held entity as the owner does, and every other property holds", run := do
      require (handCorpus.all fun steps => (replicaBootstrapConfig.run steps).safe)
        "a seeded schedule with held entities is unsafe under checkpoints"
      let search ← searchClean replicaBootstrapConfig "prediction scope" predictionScope
        "a checkpoint with the poses only" posesOnlyConfig (·.mispredicted)
      pure s!"seeded corpus clean ({handCorpus.length}); {search}" },
    controls := [
      violationControlOver "control: a checkpoint with the poses only loses the predictor state a new replica needs"
        posesOnlyConfig (·.mispredicted) "prediction scope" predictionScope posesOnlyVerdict replicaBootstrapConfig
        fun (s : HandSched) => !(posesOnlyConfig.run s.steps).mispredicted],
    fuzz := { label := "fuzz: on a seeded corpus with GRABs and pushes, replicas bootstrap held entities' predictions from checkpoints, nodes take the island over while entities are held, and the control mispredicts", run := do
      let runs := handCorpus.map (recorded replicaBootstrapConfig)
      require (runs.all (·.safe)) "a seeded schedule with held entities is unsafe under checkpoints"
      let checked := runs.flatMap predictions
      let pushed := countWhere checked fun p => p.holds.any fun (_, track) => track.velocitySamples.any (· != atRest)
      let bootstraps := countWhere (runs.flatMap syncPredictions) fun (sync, p) =>
        sync.restarted && sync.base > 0 && !p.holds.isEmpty
      let takes := countWhere (runs.flatMap takePredictions) (!·.holds.isEmpty)
      let mispredicting := countWhere handCorpus fun steps => (posesOnlyConfig.run steps).mispredicted
      require (pushed > 0) "no checked prediction held a push's sample on the corpus"
      require (bootstraps > 0) "no replica bootstrapped a held entity's prediction from a checkpoint on the corpus"
      require (takes > 0) "no node took the island over while an entity was held on the corpus"
      require (mispredicting > 0) "the poses-only checkpoint never mispredicted on the corpus"
      pure s!"{handCorpus.length} schedules, {checked.length} predictions checked, {pushed} with a push's sample: {bootstraps} bootstraps from a checkpoint with a held entity, {takes} takes of the island with one; the control mispredicts on {mispredicting}" } }

/-! ## replica-prediction-pins -/

/-- The shortest counterexample of the checkpoint with the poses only, from the breadth-first search of
    the prediction scope; Plausible's shrink at seed 0x5EED is also 10 steps, with the GRAB in tick 1.
    A claims the island and commits tick 1; the GRAB of entity 1 lands in tick 2, and the checkpoint at
    tick 2 has no hold. B reads tick 2 as a new replica and bootstraps from that checkpoint, so it holds
    nothing while A holds entity 1. -/
def pinnedPosesOnly : String :=
  "[tick(A) deliver(0) deliver(0) tick(A) deliver(0) deliver(0) grab(1) tick(A) deliver(0) tick(B)]"

def replicaPredictionPins : List Pin := [
  { name := "checkpoint with the poses only", config := posesOnlyConfig, violated := (·.mispredicted),
    schedule := pinnedPosesOnly, correct := replicaBootstrapConfig }]

def replicaPredictionPinsNode : SysNode :=
  pinsNode "replica-prediction-pins" ["replica-prediction"] replicaPredictionPins

end Hidama.System
