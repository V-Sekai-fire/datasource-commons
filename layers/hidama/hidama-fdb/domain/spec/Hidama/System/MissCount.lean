import Hidama.System.Inputs
/-!
# hidama — the miss count (the minimal cluster, mechanism 4)

The fenced takeover counts a replica's misses on its successful reads only: a read that sees the
owner, epoch and tick of the last one is a miss, a read that sees a change starts the count again at
0, and a read that fails neither counts nor resets. This node makes that rule a property over every
schedule. The harness keeps its own tally of each replica's unchanged successful reads, and
`takeoverAfterMisses` (part of `safe`) says every takeover a replica begins follows `miss_threshold`
of them. So an outage of the store, where every node's reads fail and the owner cannot commit, never
brings a replica nearer a takeover: once the store is back, the replica needs `miss_threshold` fresh
unchanged reads, and the owner's next commit starts the count again. The lease's expiry is not the
miss count; a claim after the TTL is the claim path.

Node `miss-count`, with gold, invariant, planted-false control and seeded fuzz:
* gold — under the miss count the serialized history folds to the store; across an outage of both
  nodes the replica's failed reads keep its count, no takeover begins, and the owner's first commit
  after the outage starts the count again.
* invariant — every property holds, exhaustively in the miss scope (an outage of both nodes), where a
  replica that counts its failed reads takes over once the store is back.
* control — that replica: Plausible shrinks it, the replay is 1-minimal, and the breadth-first search
  gives the shortest one.
* fuzz — on the seeded corpus replicas' reads fail, some while every node is cut, islands are still
  taken over, and the control takes over early.

Node `miss-count-pins` pins the shortest counterexample of the replica that counts its failed reads.
-/
namespace Hidama.System

/-- The fenced takeover's model: replicas that take over after two misses. -/
def missCountConfig : SimConfig := takeoverConfig

/-- The planted-false miss count: a replica's failed read counts as a miss. -/
def countsFailedReadsConfig : SimConfig := { missCountConfig with countsFailedReads := true }

/-- Enough ticks for a claim, a replica's read, a failed read and the read after the store is back,
    with both nodes cut. -/
def missScope : Budget := { ticks := 5, drops := 0, crashes := 0, cuts := 2, unknowns := 0, releases := 0 }

/-! ## Known-answer schedules -/

/-- A claims the island and commits tick 1; B reads it. The store goes away for both nodes: A cannot
    commit and B's two reads fail. Once both heal, B's read sees the island unchanged (its first
    miss), A commits tick 2, and B's next read sees the change and starts its count again. No
    takeover begins. A replica that counted the failed reads would take over at the read after the
    outage, from an owner that never stopped. -/
def storeOutage : String :=
  "[tick(A) deliver(0) deliver(0) tick(A) deliver(0) deliver(0) tick(B) cut(A) cut(B) tick(A) tick(B) tick(B) heal(A) heal(B) tick(B) tick(A) deliver(0) deliver(0) tick(B)]"

/-- The step, from 1, of the read after the outage in `storeOutage`. -/
def storeOutageReadAfter : Nat := 15

/-! ## Reads in a recorded run -/

/-- A replica read of a recorded run: the node, whether it succeeded, and the misses after it. -/
structure ReplicaRead where
  node      : Nat
  succeeded : Bool
  misses    : Nat
  deriving DecidableEq, Repr

def replicaReads (run : SimState) : List ReplicaRead :=
  run.trace.toList.filterMap fun event =>
    match event with
    | .read node island misses => some { node, succeeded := island.isSome, misses }
    | _ => none

/-- The failed replica reads of a recorded run taken while every node was cut: reads in an outage of
    the store. -/
def outageReads (cfg : SimConfig) (run : SimState) : Nat := Id.run do
  let mut cut : List Nat := []
  let mut count := 0
  for event in run.trace do
    match event with
    | .step (.cut node) => cut := (node % cfg.nodeCount) :: cut.erase (node % cfg.nodeCount)
    | .step (.heal node) => cut := cut.erase (node % cfg.nodeCount)
    | .read _ none _ => if cut.length == cfg.nodeCount then count := count + 1
    | _ => pure ()
  return count

/-! ## miss-count -/

def missCountNode (countsFailedVerdict : Verdict) : SysNode :=
  { name := "miss-count", deps := ["fenced-takeover"],
    gold := { label := "gold: under the miss count the serialized history folds to the store; across an outage of both nodes the replica's failed reads keep its count, no takeover begins, and the owner's next commit starts the count again", run := do
      require (scheduleCorpus.all fun steps => missCountConfig.historyGold (missCountConfig.run steps))
        "a seeded schedule's history does not fold to the store under the miss count"
      let outage ← parsePinned storeOutage
      let outageRun := recorded missCountConfig outage.steps
      let expected : List ReplicaRead := [
        { node := 2, succeeded := true, misses := 0 }, { node := 2, succeeded := false, misses := 0 },
        { node := 2, succeeded := false, misses := 0 }, { node := 2, succeeded := true, misses := 1 },
        { node := 2, succeeded := true, misses := 0 }]
      require ((replicaReads outageRun).filter (·.node == 2) == expected)
        s!"B's reads across the outage do not keep and then restart its count: {repr ((replicaReads outageRun).filter (·.node == 2))}"
      require ((takeoverOutcomes missCountConfig outageRun).isEmpty && outageRun.safe && outageRun.log.length == 2)
        s!"a takeover began across the outage, or A did not commit tick 2: {repr (takeoverOutcomes missCountConfig outageRun)}"
      let countedRun := recorded countsFailedReadsConfig outage.steps
      require ((takeoverOutcomes countsFailedReadsConfig countedRun).map (·.step) == [storeOutageReadAfter] &&
          countedRun.earlyTakeover)
        s!"the replica that counts its failed reads does not take over at the read after the outage (step {storeOutageReadAfter}): {repr (takeoverOutcomes countsFailedReadsConfig countedRun)}"
      pure s!"{scheduleCorpus.length} schedules fold to the store; across the outage B's count stays at 0, its read after it is its first miss, A's tick 2 starts it again, and no takeover begins; counting the failed reads takes over at step {storeOutageReadAfter}" },
    invariant := { label := "invariant: under the miss count every takeover follows miss-threshold unchanged successful reads, and every other property holds", run := do
      require (scheduleCorpus.all fun steps => (missCountConfig.run steps).safe)
        "a seeded schedule is unsafe under the miss count"
      let search ← searchClean missCountConfig "miss scope" missScope "a replica that counts its failed reads"
        countsFailedReadsConfig (·.earlyTakeover)
      pure s!"seeded corpus clean ({scheduleCorpus.length}); {search}" },
    controls := [
      violationControl "control: a replica that counts its failed reads takes over after an outage of the store"
        countsFailedReadsConfig (·.earlyTakeover) "miss scope" missScope countsFailedVerdict missCountConfig
        fun s => !(countsFailedReadsConfig.run s.steps).earlyTakeover],
    fuzz := { label := "fuzz: on the seeded corpus replicas' reads fail, some while every node is cut, islands are still taken over, and the control takes over early", run := do
      let runs := scheduleCorpus.map (recorded missCountConfig)
      require (runs.all (·.safe)) "a seeded schedule is unsafe under the miss count"
      let failed := runs.foldl (fun total run => total + failedReads run) 0
      let outage := runs.foldl (fun total run => total + outageReads missCountConfig run) 0
      let takeovers := countWhere (runs.flatMap (takeoverOutcomes missCountConfig)) (·.committed)
      let early := countWhere scheduleCorpus fun steps => (countsFailedReadsConfig.run steps).earlyTakeover
      require (failed > 0) "no replica read failed on the corpus"
      require (outage > 0) "no replica read failed while every node was cut"
      require (takeovers > 0) "no island was taken over under the miss count"
      require (early > 0) "the replica that counts its failed reads never took over early on the corpus"
      pure s!"{scheduleCorpus.length} schedules, {failed} replica reads failed ({outage} while every node was cut); {takeovers} takeovers committed; the control takes over early on {early}" } }

/-! ## miss-count-pins -/

/-- The shortest counterexample of the replica that counts its failed reads, from the breadth-first
    search of the miss scope; Plausible's shrink at seed 0x5EED is also 7 steps. A claims the island;
    B reads A's live lease and starts its count at 0; B is cut and its failed read counts as a miss;
    once B heals, one read that sees the island unchanged brings the count to 2 and B begins a
    takeover after a single unchanged read. -/
def pinnedCountsFailedReads : String :=
  "[tick(A) deliver(0) tick(B) cut(B) tick(B) heal(B) tick(B)]"

def missCountPins : List Pin := [
  { name := "replica that counts its failed reads", config := countsFailedReadsConfig,
    violated := (·.earlyTakeover), schedule := pinnedCountsFailedReads, correct := missCountConfig }]

def missCountPinsNode : SysNode := pinsNode "miss-count-pins" ["miss-count"] missCountPins

end Hidama.System
