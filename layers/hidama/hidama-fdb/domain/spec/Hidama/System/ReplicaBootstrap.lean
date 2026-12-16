import Hidama.System.MissCount
/-!
# hidama — replica bootstrap and re-replication (the minimal cluster, mechanism 5)

A replica keeps a world of its own. The owner's tick commit at every `checkpointEvery`-th tick also
writes a durable checkpoint of its world, and the op log keeps every op after the latest checkpoint
and `opLogWindow` before it; older ops are trimmed. On each successful read a replica syncs to the
committed tick it read: a new replica bootstraps from the latest checkpoint and replays the kept
ops after it; a replica that has a world replays the ops after its own tick while they are kept,
and starts again from the checkpoint once they are not. Each takeover starts a new replica: the node
that stops owning drops its world, and on its next read it bootstraps from the latest checkpoint.
After each read the replica checks its poses against the committed poses at that tick (netphysd
checks the digest the owner commits with the tick; the model keeps the poses as a digest of the
payloads applied), and `replicasInSync` (part of `safe`) says they always match. The predictor state
the world also holds is checked by `replicaPredictsLikeOwner` (`Hidama.System.ReplicaPrediction`).

The checkpoint is written in the tick commit's own transaction, so a checkpoint is never ahead of or
behind the tick it names; netphysd must fit it in that transaction or write it in chunks under the
same tick. A node taking the island over still loads its world from the durable log (`takeWorld`);
the replica's check already holds that world to the committed one.

Node `replica-bootstrap`, with gold, invariant, planted-false control and seeded fuzz:
* gold — the serialized history folds to the store; a new replica bootstraps from the checkpoint
  and replays the op after it, then catches up op by op; a replica cut while the owner commits past
  the window starts again from the checkpoint; the node that loses a takeover bootstraps as a new
  replica.
* invariant — every property holds, exhaustively in the bootstrap scope, where a replica that
  starts from the seed never syncs once the op log has been trimmed past its first op.
* control — that replica: Plausible shrinks it, the replay is 1-minimal, and the breadth-first search
  gives the shortest one.
* fuzz — on the seeded corpus replicas bootstrap from checkpoints, catch up op by op, start again
  after falling behind, and start after takeovers, and the control falls out of sync.

Node `replica-bootstrap-pins` pins the shortest counterexample of the replica that starts from the
seed.
-/
namespace Hidama.System

/-- The miss count's model with a checkpoint every second tick and one op kept before it. -/
def replicaBootstrapConfig : SimConfig := { missCountConfig with checkpointEvery := 2, opLogWindow := 1 }

/-- The planted-false bootstrap: a replica starts from the seed instead of the latest checkpoint. -/
def seedReplicaConfig : SimConfig := { replicaBootstrapConfig with replicaStartsFromSeed := true }

/-- Enough ticks for a claim, two commits (the checkpoint at tick 2 trims tick 1's op) and a replica's
    read, with one cut. -/
def bootstrapScope : Budget := { ticks := 5, drops := 0, crashes := 0, cuts := 1, unknowns := 0, releases := 0 }

/-! ## Known-answer schedules -/

/-- A claims the island and commits ticks 1 to 3; the checkpoint at tick 2 trims tick 1's op. B reads
    tick 3: it bootstraps from the checkpoint at tick 2 and replays tick 3's op. A commits tick 4 (a
    new checkpoint); B reads it and replays tick 4's op from its own world. -/
def replicaFromCheckpoint : String :=
  "[tick(A) deliver(0) deliver(0) tick(A) deliver(0) deliver(0) tick(A) deliver(0) deliver(0) tick(A) deliver(0) deliver(0) tick(B) tick(A) deliver(0) deliver(0) tick(B)]"

/-- B syncs to tick 1 and is cut while A commits ticks 2 to 4. Once B heals, the op after its tick 1
    is trimmed (the checkpoint at tick 4 keeps only tick 4's op and the one before), so B starts again
    from the checkpoint at tick 4. -/
def replicaFallsBehind : String :=
  "[tick(A) deliver(0) deliver(0) tick(A) deliver(0) deliver(0) tick(B) cut(B) tick(A) deliver(0) deliver(0) tick(A) deliver(0) deliver(0) tick(A) deliver(0) deliver(0) heal(B) tick(B)]"

/-- B takes the island over after its misses; A's next commit is fenced and A drops its world. B
    commits ticks 2 and 3 (the checkpoint at tick 2); A reads tick 3 as a new replica and bootstraps
    from the checkpoint at tick 2. -/
def replicaAfterTakeover : String :=
  "[tick(A) deliver(0) deliver(0) tick(A) deliver(0) deliver(0) tick(B) tick(B) tick(B) deliver(0) deliver(0) tick(A) tick(B) deliver(0) deliver(0) tick(B) deliver(0) deliver(0) tick(A)]"

/-! ## Syncs in a recorded run -/

/-- A replica's sync in a recorded run. -/
structure ReplicaSync where
  node      : Nat
  base      : Nat
  reached   : Nat
  committed : Nat
  restarted : Bool
  diverged  : Bool
  deriving DecidableEq, Repr

def replicaSyncs (run : SimState) : List ReplicaSync :=
  run.trace.toList.filterMap fun event =>
    match event with
    | .sync node base reached committed restarted diverged => some { node, base, reached, committed, restarted, diverged }
    | _ => none

def ReplicaSync.synced (sync : ReplicaSync) : Bool := sync.reached == sync.committed && !sync.diverged

/-- What the syncs of a recorded run show: restarts by a replica that had synced before (it fell
    behind the op log), and restarts by a node after its world dropped (a new replica after it
    stopped owning). -/
structure SyncKinds where
  fellBehind  : Nat := 0
  afterOwning : Nat := 0

def syncKinds (run : SimState) : SyncKinds := Id.run do
  let mut synced : List Nat := []
  let mut dropped : List Nat := []
  let mut kinds : SyncKinds := {}
  for event in run.trace do
    match event with
    | .world node false _ _ => dropped := node :: dropped.erase node
    | .sync node base reached committed restarted diverged =>
      if restarted && synced.contains node then kinds := { kinds with fellBehind := kinds.fellBehind + 1 }
      if restarted && dropped.contains node then
        kinds := { kinds with afterOwning := kinds.afterOwning + 1 }
        dropped := dropped.erase node
      if reached == committed && !diverged && reached > base then synced := node :: synced.erase node
    | _ => pure ()
  return kinds

/-! ## replica-bootstrap -/

def replicaBootstrapNode (seedVerdict : Verdict) : SysNode :=
  { name := "replica-bootstrap", deps := ["miss-count"],
    gold := { label := "gold: the serialized history folds to the store under checkpoints; a new replica bootstraps from the checkpoint and catches up op by op; a replica cut past the window starts again from the checkpoint; the node that loses a takeover bootstraps as a new replica", run := do
      require (scheduleCorpus.all fun steps => replicaBootstrapConfig.historyGold (replicaBootstrapConfig.run steps))
        "a seeded schedule's history does not fold to the store under checkpoints"
      let fromCheckpoint ← parsePinned replicaFromCheckpoint
      let fromRun := recorded replicaBootstrapConfig fromCheckpoint.steps
      let fromSyncs := (replicaSyncs fromRun).filter (·.node == 2)
      require (fromSyncs == [
          { node := 2, base := 2, reached := 3, committed := 3, restarted := true, diverged := false },
          { node := 2, base := 3, reached := 4, committed := 4, restarted := false, diverged := false }] && fromRun.safe)
        s!"B does not bootstrap from the checkpoint at tick 2 and then catch up to tick 4: {repr fromSyncs}"
      let behind ← parsePinned replicaFallsBehind
      let behindRun := recorded replicaBootstrapConfig behind.steps
      let behindSyncs := (replicaSyncs behindRun).filter (·.node == 2)
      require (behindSyncs == [
          { node := 2, base := 0, reached := 1, committed := 1, restarted := true, diverged := false },
          { node := 2, base := 4, reached := 4, committed := 4, restarted := true, diverged := false }] && behindRun.safe)
        s!"B does not start again from the checkpoint at tick 4 after it falls behind: {repr behindSyncs}"
      let takeover ← parsePinned replicaAfterTakeover
      let takeoverRun := recorded replicaBootstrapConfig takeover.steps
      let lastOfA := ((replicaSyncs takeoverRun).filter (·.node == 1)).getLast?
      require (lastOfA == some { node := 1, base := 2, reached := 3, committed := 3, restarted := true, diverged := false } &&
          (syncKinds takeoverRun).afterOwning == 1 && takeoverRun.safe)
        s!"A does not bootstrap from the checkpoint at tick 2 as a new replica after B takes over: {repr lastOfA}"
      let seedRun := recorded seedReplicaConfig fromCheckpoint.steps
      require (((replicaSyncs seedRun).filter (·.node == 2)).all (!·.synced) && seedRun.replicaUnsynced)
        "the replica that starts from the seed syncs although tick 1's op is trimmed"
      pure s!"{scheduleCorpus.length} schedules fold to the store; B bootstraps from the checkpoint at tick 2 and catches up to tick 4, starts again from the checkpoint at tick 4 after it falls behind, and A bootstraps as a new replica after the takeover; the replica that starts from the seed never syncs" },
    invariant := { label := "invariant: under checkpoints, after each read a replica's world is the committed world, and every other property holds", run := do
      require (scheduleCorpus.all fun steps => (replicaBootstrapConfig.run steps).safe)
        "a seeded schedule is unsafe under checkpoints"
      let search ← searchClean replicaBootstrapConfig "bootstrap scope" bootstrapScope
        "a replica that starts from the seed" seedReplicaConfig (·.replicaUnsynced)
      pure s!"seeded corpus clean ({scheduleCorpus.length}); {search}" },
    controls := [
      violationControl "control: a replica that starts from the seed never syncs once the op log is trimmed past its first op"
        seedReplicaConfig (·.replicaUnsynced) "bootstrap scope" bootstrapScope seedVerdict replicaBootstrapConfig
        fun s => !(seedReplicaConfig.run s.steps).replicaUnsynced],
    fuzz := { label := "fuzz: on the seeded corpus replicas bootstrap from checkpoints, catch up op by op, start again after falling behind and after takeovers, and the control falls out of sync", run := do
      let runs := scheduleCorpus.map (recorded replicaBootstrapConfig)
      require (runs.all (·.safe)) "a seeded schedule is unsafe under checkpoints"
      let syncs := runs.flatMap replicaSyncs
      let fromCheckpoint := countWhere syncs fun s => s.restarted && s.base > 0
      let caughtUp := countWhere syncs fun s => !s.restarted && s.reached > s.base
      let kinds := runs.map syncKinds
      let fellBehind := kinds.foldl (fun total k => total + k.fellBehind) 0
      let afterOwning := kinds.foldl (fun total k => total + k.afterOwning) 0
      let unsynced := countWhere scheduleCorpus fun steps => (seedReplicaConfig.run steps).replicaUnsynced
      require (fromCheckpoint > 0) "no replica bootstrapped from a checkpoint on the corpus"
      require (caughtUp > 0) "no replica caught up op by op on the corpus"
      require (fellBehind > 0) "no replica fell behind the op log and started again on the corpus"
      require (afterOwning > 0) "no node started as a new replica after it stopped owning on the corpus"
      require (unsynced > 0) "the replica that starts from the seed never fell out of sync on the corpus"
      pure s!"{scheduleCorpus.length} schedules, {syncs.length} replica syncs: {fromCheckpoint} from a checkpoint, {caughtUp} op by op, {fellBehind} after falling behind, {afterOwning} after owning; the control falls out of sync on {unsynced}" } }

/-! ## replica-bootstrap-pins -/

/-- The shortest counterexample of the replica that starts from the seed, from the breadth-first
    search of the bootstrap scope; Plausible's shrink at seed 0x5EED is the same 9 steps. A claims
    the island and commits ticks 1 and 2; the checkpoint at tick 2 trims tick 1's op. B reads tick 2
    as a new replica and starts from the seed, so it cannot replay tick 1 and stays behind. -/
def pinnedSeedReplica : String :=
  "[tick(A) deliver(0) deliver(0) tick(A) deliver(0) deliver(0) tick(A) deliver(0) tick(B)]"

def replicaBootstrapPins : List Pin := [
  { name := "replica that starts from the seed", config := seedReplicaConfig, violated := (·.replicaUnsynced),
    schedule := pinnedSeedReplica, correct := replicaBootstrapConfig }]

def replicaBootstrapPinsNode : SysNode := pinsNode "replica-bootstrap-pins" ["replica-bootstrap"] replicaBootstrapPins

end Hidama.System
