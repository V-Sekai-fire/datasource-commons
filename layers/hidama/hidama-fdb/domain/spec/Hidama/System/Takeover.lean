import Hidama.System.Witnesses
/-!
# hidama — the fenced takeover (the minimal cluster, mechanism 1)

A standby no longer waits for the owner's lease to expire. A replica, a node without a world, reads the
island on each of its ticks. A read that sees the owner, epoch and tick of the replica's last read is a
miss, and a read that sees a change starts the count again at 0. A read that fails, because the replica
is cut from the store, neither counts nor resets. Once the misses reach the threshold while the lease
is another node's and still live, the replica sends a takeover: one transaction that requires the
stored owner, epoch and tick it read and writes (me, epoch + 1), with no expiry check. The epoch bump
fences the old owner, as a claim does. A lease that is free or expired still goes to the claim.

Node `fenced-takeover`, with gold, invariant, planted-false control and seeded fuzz:
* gold — under the takeover the serialized history folds to the store; a takeover lands while the
  old lease is live and fences the old owner's next commit; a cut replica keeps its count; a takeover
  that the owner's next commit overtakes conflicts.
* invariant — every property of the merged model holds under the takeover, exhaustively in the
  takeover scope, where a takeover that keeps the epoch splits the brain.
* control — the takeover that keeps the epoch splits the brain: Plausible shrinks it, the replay is
  1-minimal, and the breadth-first search gives the shortest one.
* fuzz — on the seeded corpus islands are taken over, some while the old lease is live, some
  takeovers conflict because the owner committed, replicas' reads fail, and the control splits the
  brain.

Node `takeover-pins` pins the shortest split brain of the takeover that keeps the epoch, as the
pinned counterexamples of the system witnesses are pinned.
-/
namespace Hidama.System

open Hidama.RelEngine (Fact)

/-- The merged model (the same-attempt resend) with replicas that take over after two misses. The TTL
    leaves room for a takeover before the old lease expires. -/
def takeoverConfig : SimConfig :=
  { resendConfig with ttl := 4, missThreshold := 2, decisionRules := replicaNodeRules }

/-- The planted-false takeover: it keeps the old owner's epoch. -/
def keepsEpochConfig : SimConfig :=
  { takeoverConfig with program := leaseProgram .ownerAndEpoch .monotone .keepsEpoch }

/-- Enough ticks for two misses, a takeover and the commit after it, with one cut so that a replica's
    read can fail, and one `commitUnknown`. -/
def takeoverScope : Budget := { ticks := 7, drops := 0, crashes := 0, cuts := 1, unknowns := 1, releases := 0 }

/-! ## Known-answer schedules -/

/-- A claims the island and commits a tick; B reads it three times and takes it over while A's lease
    is live; A's next commit is fenced. -/
def liveTakeover : String :=
  "[tick(A) deliver(0) deliver(0) tick(A) deliver(0) deliver(0) tick(B) tick(B) tick(B) deliver(0) deliver(0) tick(A)]"

/-- As `liveTakeover`, but B's read fails twice, once before its second successful read and once
    before its third. A failed read neither counts nor resets, so the takeover begins at the third
    successful read, the last step. A failed read that counted would begin it at step 11; one that
    reset the count would not begin it at all. -/
def cutReplica : String :=
  "[tick(A) deliver(0) deliver(0) tick(A) deliver(0) deliver(0) tick(B) cut(B) tick(B) heal(B) tick(B) cut(B) tick(B) heal(B) tick(B)]"

/-- B's takeover is in flight when A commits its next tick, so the takeover conflicts. -/
def overtakenTakeover : String :=
  "[tick(A) deliver(0) deliver(0) tick(A) deliver(0) deliver(0) tick(B) tick(B) tick(B) tick(A) deliver(1) deliver(0)]"

/-! ## Takeovers in a recorded run -/

/-- A run of `cfg` that records its trace. -/
def recorded (cfg : SimConfig) (steps : List Step) : SimState := { cfg with record := true }.run steps

def isTakeover (request : List Fact) : Bool := request.any (·.rel == "req_takeover")

/-- The replica's clock a takeover request carries. -/
def takeoverNow (request : List Fact) : Option Nat :=
  request.findSome? fun requested =>
    match requested.rel, requested.args with
    | "req_takeover", [_, _, _, _, _, now, _] => now.toNat?
    | _, _ => none

/-- What became of a takeover a recorded run began: the step that began it (from 1), whether the
    lease it read was live by the replica's clock, and whether it committed or conflicted. -/
structure TakeoverOutcome where
  step       : Nat
  live       : Bool
  committed  : Bool
  conflicted : Bool
  deriving DecidableEq, Repr

/-- The takeovers of a recorded run, in begin order. The store's record is followed through the
    applied commits, so each begin is judged against the lease it read. -/
def takeoverOutcomes (cfg : SimConfig) (run : SimState) : List TakeoverOutcome := Id.run do
  let mut current := cfg.freeRecord
  let mut step := 0
  let mut found : Array ((Nat × Nat) × TakeoverOutcome) := #[]
  for event in run.trace do
    match event with
    | .step _ => step := step + 1
    | .begin node sequence request _ =>
      if isTakeover request then
        let live := (takeoverNow request).any (· < current.lease.expiry)
        found := found.push ((node, sequence), { step, live, committed := false, conflicted := false })
    | .commit node sequence stored _ island =>
      if stored == .applied then current := (recordOfFacts island).getD current
      found := found.map fun (key, outcome) =>
        if key == (node, sequence) then
          (key, { outcome with committed := stored == .applied, conflicted := stored == .conflict })
        else (key, outcome)
    | _ => pure ()
  return found.toList.map (·.2)

/-- The replica reads of a recorded run that failed. -/
def failedReads (run : SimState) : Nat :=
  countWhere run.trace.toList fun event =>
    match event with
    | .read _ none _ => true
    | _ => false

/-! ## fenced-takeover -/

def fencedTakeoverNode (keepsEpochVerdict : Verdict) : SysNode :=
  { name := "fenced-takeover", deps := [],
    gold := { label := "gold: under the takeover the serialized history folds to the store; a takeover lands while the old lease is live and fences the old owner; a cut replica keeps its count; the owner's next commit overtakes a takeover in flight", run := do
      let verdict ← checkSeeded scheduleInstances scheduleSize fun (s : Sched) =>
        takeoverConfig.historyGold (takeoverConfig.run s.steps)
      let summary ← expectHolds verdict (countWhere scheduleCorpus fun steps =>
        !takeoverConfig.historyGold (takeoverConfig.run steps)) scheduleCorpus.length
      let live ← parsePinned liveTakeover
      let liveRun := recorded takeoverConfig live.steps
      require (takeoverOutcomes takeoverConfig liveRun == [{ step := 9, live := true, committed := true, conflicted := false }])
        s!"B does not take the live lease over at its third read: {repr (takeoverOutcomes takeoverConfig liveRun)}"
      require (liveRun.verdicts.any fun v => v.node == 1 && v.fenced && !v.leaseHeld)
        "A's next commit is not fenced after the takeover"
      require liveRun.safe "the live takeover is unsafe"
      let cut ← parsePinned cutReplica
      let cutOutcomes := takeoverOutcomes takeoverConfig (recorded takeoverConfig cut.steps)
      require (cutOutcomes.map (·.step) == [cut.steps.length])
        s!"the cut replica's takeover does not begin at its third successful read (step {cut.steps.length}): {repr cutOutcomes}"
      let overtaken ← parsePinned overtakenTakeover
      let overtakenRun := recorded takeoverConfig overtaken.steps
      require (takeoverOutcomes takeoverConfig overtakenRun == [{ step := 9, live := true, committed := false, conflicted := true }])
        s!"the overtaken takeover does not conflict: {repr (takeoverOutcomes takeoverConfig overtakenRun)}"
      require overtakenRun.safe "the overtaken takeover is unsafe"
      pure s!"{summary}; the live takeover lands at B's third read and fences A, the cut replica sends its takeover at step {cut.steps.length}, and the overtaken takeover conflicts" },
    invariant := { label := "invariant: under the takeover, at most one writer per island epoch, each belief and the owner's world match the log, and no fence is false", run := do
      let verdict ← checkSeeded scheduleInstances scheduleSize (safeUnder takeoverConfig)
      let summary ← expectHolds verdict (countWhere scheduleCorpus fun steps => !(takeoverConfig.run steps).safe)
        scheduleCorpus.length
      let search ← searchClean takeoverConfig "takeover scope" takeoverScope "a takeover that keeps the epoch"
        keepsEpochConfig (·.splitBrain)
      pure s!"{summary}; {search}" },
    controls := [
      violationControl "control: a takeover that keeps the epoch splits the brain" keepsEpochConfig (·.splitBrain)
        "takeover scope" takeoverScope keepsEpochVerdict takeoverConfig
        fun s => !(keepsEpochConfig.run s.steps).splitBrain],
    fuzz := { label := "fuzz: on the seeded corpus islands are taken over, some while the old lease is live, some takeovers conflict because the owner committed, replicas' reads fail, and the control splits the brain", run := do
      let runs := scheduleCorpus.map (recorded takeoverConfig)
      require (runs.all (·.safe)) "a seeded schedule is unsafe under the takeover"
      let outcomes := runs.flatMap (takeoverOutcomes takeoverConfig)
      let committed := countWhere outcomes (·.committed)
      let live := countWhere outcomes fun outcome => outcome.committed && outcome.live
      let conflicted := countWhere outcomes (·.conflicted)
      let failed := runs.foldl (fun total run => total + failedReads run) 0
      let split := countWhere scheduleCorpus fun steps => (keepsEpochConfig.run steps).splitBrain
      require (committed > 0) "no seeded schedule took an island over"
      require (live > 0) "no takeover on the corpus landed while the old lease was live"
      require (conflicted > 0) "no takeover on the corpus conflicted with the owner's commit"
      require (failed > 0) "no replica read failed on the corpus"
      require (split > 0) "a takeover that keeps the epoch never split the brain on the corpus"
      pure s!"{scheduleCorpus.length} schedules, {outcomes.length} takeovers begun, {committed} committed ({live} while the old lease was live), {conflicted} conflicted; {failed} replica reads failed; the control splits the brain on {split}" } }

/-! ## takeover-pins -/

/-- The shortest split brain of the takeover that keeps the epoch, from the breadth-first search of
    the takeover scope (Plausible's shrink at seed 0x5EED is 13 steps). A writes tick 1 under epoch 1;
    B takes the island over and keeps epoch 1; B writes tick 2 under epoch 1. -/
def pinnedKeepsEpoch : String :=
  "[tick(A) deliver(0) deliver(0) tick(A) deliver(0) tick(B) tick(B) tick(B) deliver(1) deliver(1) tick(B) deliver(1)]"

def takeoverPins : List Pin := [
  { name := "takeover that keeps the epoch", config := keepsEpochConfig, violated := (·.splitBrain),
    schedule := pinnedKeepsEpoch, correct := takeoverConfig }]

def takeoverPinsNode : SysNode := pinsNode "takeover-pins" ["fenced-takeover"] takeoverPins

end Hidama.System
