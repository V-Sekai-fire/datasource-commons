import Hidama.System.ReplicaPrediction
/-!
# hidama — the schedules file (`corpus/system-schedules-v1.txt`)

The schedules the fork's C++ gates replay through a fault-injecting `MemTxn`: every pinned
counterexample under its control and under its correct configuration, and the known-answer
schedules of the takeover, the speculative chain, client inputs, the miss count, replica bootstrap
and replica prediction, each with the trace of its recorded run. `system-witnesses --write <path>`
writes the file; a plain run regenerates it and fails when the committed file differs, so the file
cannot drift from the model. The header of the file states format 1.
-/
namespace Hidama.System

open Hidama.RelEngine (Fact Rule)
open Hidama.IslandLease (Op)
open Hidama.Storage (Store)

/-- A schedule under one configuration, as one block of the file. -/
structure ScheduleCase where
  name     : String
  about    : String
  config   : SimConfig
  schedule : String

/-! ## The configuration line -/

def sameRules (left right : List Rule) : Bool :=
  left.length == right.length && (left.zip right).all fun (a, b) =>
    a.head == b.head && a.body == b.body && a.varCount == b.varCount

/-- The fence, release and takeover modes of a lease program, found by comparing its rules with every
    `leaseProgram`, so the line names what the configuration runs. -/
def programModes (program : Program) : Option (String × String × String) :=
  let fences := [(Fence.ownerAndEpoch, "owner-and-epoch"), (Fence.removed, "removed")]
  let releases := [(ReleaseMode.monotone, "monotone"), (ReleaseMode.resetsToOne, "resets-to-one")]
  let takeovers := [(TakeoverMode.bumpsEpoch, "bumps-epoch"), (TakeoverMode.keepsEpoch, "keeps-epoch")]
  let combinations := fences.flatMap fun fence => releases.flatMap fun release => takeovers.map (fence, release, ·)
  (combinations.find? fun (fence, release, takeover) =>
    let leaseRules := (leaseProgram fence.1 release.1 takeover.1).rules
    sameRules (program.rules.take leaseRules.length) leaseRules).map
    fun (fence, release, takeover) => (fence.2, release.2, takeover.2)

def ownerLoopName : OwnerLoop → String
  | .noWorld => "none"
  | .netphysdToday => "netphysd-today"
  | .recognizeAnyAttempt => "recognize-any-attempt"
  | .resendSameAttempt => "resend-same-attempt"

def unknownName : UnknownHandling → String
  | .reread => "reread"
  | .countAsSuccess => "count-as-success"
  | .replay => "replay"
  | .replayRecognizingOwnCommit => "replay-recognizing-own-commit"

def configLine (cfg : SimConfig) : Except String String := do
  let some (fence, release, takeover) := programModes cfg.program
    | throw "a configuration whose rules are no leaseProgram"
  let replicas := sameRules cfg.decisionRules replicaNodeRules
  unless replicas == decide (cfg.missThreshold > 0) && (replicas || sameRules cfg.decisionRules nodeRules) do
    throw "a configuration whose node rules do not match its miss threshold"
  pure ("\t".intercalate ["config", s!"nodes={cfg.nodeCount}", s!"island={cfg.island}", s!"ttl={cfg.ttl}",
    s!"timeout={cfg.timeoutTicks}", s!"owner-loop={ownerLoopName cfg.ownerLoop}",
    s!"unknown={unknownName cfg.unknownHandling}", s!"fence={fence}", s!"release={release}",
    s!"takeover={takeover}", s!"miss-threshold={cfg.missThreshold}", s!"chain-depth={cfg.chainDepth}",
    s!"input-delay={cfg.inputDelay}", s!"counts-failed-reads={if cfg.countsFailedReads then 1 else 0}",
    s!"checkpoint-every={cfg.checkpointEvery}", s!"op-log-window={cfg.opLogWindow}",
    s!"replica-starts-from-seed={if cfg.replicaStartsFromSeed then 1 else 0}",
    s!"checkpoint-poses-only={if cfg.checkpointPosesOnly then 1 else 0}"])

/-! ## The trace -/

/-- The stored island as fields: `owner= epoch= expiry=`, or `lease=absent` once a release that resets
    the epoch has cleared the lease (fork `main`'s `leaseRelease` clears the key), then `tick=`. -/
def islandFields (island : List Fact) : Except String (List String) := do
  let some state := island.find? (·.rel == "state") | throw "an island without its tick"
  let [_, tick] := state.args | throw s!"a malformed tick {state.args}"
  let lease ← match island.find? (·.rel == "lease") with
    | some lease =>
      match lease.args with
      | [_, owner, epoch, expiry] => pure [s!"owner={owner}", s!"epoch={epoch}", s!"expiry={expiry}"]
      | args => throw s!"a malformed lease {args}"
    | none => pure ["lease=absent"]
  let inputField := match island.find? (·.rel == "input") with
    | some inp => match inp.args with
      | [_, due, client, seq] => [s!"input={due}/{client}/{seq}"]
      | _ => []
    | none => []
  pure (lease ++ [s!"tick={tick}"] ++ inputField)

/-- A payload as `<node>/<turn>`. -/
def payloadText (payload : Payload) : String := s!"{payload.node}/{payload.turn}"

/-- A predictor state as `<entity>@<corrected-tick>:<base>:<velocity samples, oldest first>`, one per
    held entity, separated by `;`. -/
def holdsText (holds : Holds) : String :=
  ";".intercalate (holds.map fun (entity, track) =>
    s!"{entity}@{track.correctedTick}:{track.base}:{",".intercalate (track.velocitySamples.map toString)}")

/-- A tick's hold ops as a `hand=` field, in the order the tick applies them: `grab:<entity>:<pose>` or
    `sample:<entity>:<value>`; none when the tick has no hold op. -/
def handFields : List HandOp → List String
  | [] => []
  | hand => [s!"hand={",".intercalate (hand.map fun op => match op with
      | .grab entity pose => s!"grab:{entity}:{pose}"
      | .sample entity value => s!"sample:{entity}:{value}")}"]

/-- A request as its op and arguments, in netphys call order. -/
def opFields (request : List Fact) : Except String (List String) :=
  if isInput request then
    match inputOfRequest request with
    | some (client, seq) => pure ["input", s!"client={client}", s!"seq={seq}"]
    | none => throw "a malformed input request"
  else
  let payload := match payloadOfRequest request with
    | { node := 0, .. } => []
    | p => s!"payload={payloadText p}" :: (match p.input with | none => [] | some (n, seq) => [s!"input={n}/{seq}"]) ++
        handFields p.hand
  match opOfRequest request with
  | some (.claim me now ttl) => pure ["claim", s!"me={me}", s!"now={now}", s!"ttl={ttl}"]
  | some (.renew me e now ttl) => pure ["renew", s!"me={me}", s!"epoch={e}", s!"now={now}", s!"ttl={ttl}"]
  | some (.transfer frm dst e now ttl) =>
    pure ["transfer", s!"from={frm}", s!"to={dst}", s!"epoch={e}", s!"now={now}", s!"ttl={ttl}"]
  | some (.commit me e prevTick now ttl) =>
    pure (["commit", s!"me={me}", s!"epoch={e}", s!"prev-tick={prevTick}", s!"now={now}", s!"ttl={ttl}"] ++ payload)
  | some (.release me e) => pure ["release", s!"me={me}", s!"epoch={e}"]
  | some (.takeover me o e t now ttl) =>
    pure ["takeover", s!"me={me}", s!"owner={o}", s!"epoch={e}", s!"tick={t}", s!"now={now}", s!"ttl={ttl}"]
  | none => throw "a request that is no lease op"

def toldName : ReplyOutcome → String
  | .committed => "committed"
  | .conflict => "conflict"
  | .unknown => "unknown"

def storedName : StoreOutcome → String
  | .applied => "applied"
  | .conflict => "conflict"
  | .lost => "lost"

def flag (value : Bool) : String := if value then "1" else "0"

/-- Transaction ids `t1`, `t2`, … in begin order: a begun transaction by its node and sequence, and
    the last refused one of each node, which a verdict names. -/
structure TxnNames where
  count   : Nat := 0
  begun   : List ((Nat × Nat) × Nat) := []
  refused : List (Nat × Nat) := []

def TxnNames.name (names : TxnNames) (node sequence : Nat) : Except String String :=
  match names.begun.lookup (node, sequence) with
  | some id => pure s!"t{id}"
  | none => throw s!"no begin for node {node}, request {sequence}"

def TxnNames.retry (names : TxnNames) (node : Nat) : Option Nat → Except String (List String)
  | none => pure []
  | some sequence => do pure [s!"retry={← names.name node sequence}"]

/-- The lines of a recorded run's trace. -/
def traceLines (trace : Array TraceEvent) : Except String (List String) := do
  let mut names : TxnNames := {}
  let mut lines : Array String := #[]
  for event in trace do
    match event with
    | .step step => lines := lines.push s!"step\t{renderStep step}"
    | .read node (some island) misses =>
      lines := lines.push ("\t".intercalate (["read", toString node, "ok"] ++ (← islandFields island) ++ [s!"misses={misses}"]))
    | .read node none misses => lines := lines.push ("\t".intercalate ["read", toString node, "failed", s!"misses={misses}"])
    | .begin node sequence request retry =>
      let id := names.count + 1
      let retried ← names.retry node retry
      names := { names with count := id, begun := ((node, sequence), id) :: names.begun }
      lines := lines.push ("\t".intercalate (["begin", s!"t{id}", toString node] ++ (← opFields request) ++ retried))
    | .refused node request retry =>
      let id := names.count + 1
      let retried ← names.retry node retry
      names := { names with count := id, refused := (node, id) :: names.refused.filter (·.1 != node) }
      lines := lines.push ("\t".intercalate (["refused", s!"t{id}", toString node] ++ (← opFields request) ++ retried))
    | .commit node sequence stored told island =>
      lines := lines.push ("\t".intercalate
        (["commit", ← names.name node sequence, storedName stored, toldName told] ++ (← islandFields island)))
    | .dropCommit node sequence => lines := lines.push s!"drop\t{← names.name node sequence}\tcommit"
    | .dropReply node sequence => lines := lines.push s!"drop\t{← names.name node sequence}\treply"
    | .reply node sequence told received =>
      lines := lines.push
        s!"reply\t{← names.name node sequence}\t{toldName told}\t{if received then "received" else "ignored"}"
    | .timeout node sequence => lines := lines.push s!"timeout\t{← names.name node sequence}\t{node}"
    | .verdict node fenced leaseHeld =>
      let some id := names.refused.lookup node | throw s!"a verdict with no refused commit of node {node}"
      lines := lines.push
        s!"verdict\tt{id}\t{if fenced then "fenced" else "own-commit"}\tlease-held={flag leaseHeld}"
    | .world node true epoch applied =>
      lines := lines.push s!"world\t{node}\ttake\tepoch={epoch}\tapplied={",".intercalate (applied.map payloadText)}"
    | .world node false _ _ => lines := lines.push s!"world\t{node}\tdrop"
    | .sync node base reached committed restarted diverged =>
      lines := lines.push ("\t".intercalate ["sync", toString node, s!"from={base}", s!"reached={reached}",
        s!"committed={committed}", s!"restarted={if restarted then 1 else 0}", s!"diverged={if diverged then 1 else 0}"])
    | .predict node tick holds restarted matched =>
      lines := lines.push ("\t".intercalate ["predict", toString node, s!"tick={tick}", s!"restarted={flag restarted}",
        s!"matched={flag matched}", s!"held={holdsText holds}"])
    | .stage node tick payload unresolved =>
      lines := lines.push ("\t".intercalate (["stage", toString node, s!"tick={tick}", s!"payload={payloadText payload}",
        s!"unresolved={unresolved}"] ++ handFields payload.hand))
  return lines.toList

/-! ## Blocks and the file -/

def blockLines (case : ScheduleCase) : Except String (List String) := do
  let some sched := Sched.parse case.schedule | throw s!"the {case.name} schedule does not parse"
  let run := ({ case.config with record := true } : SimConfig).run sched.steps
  unless run.errors.isEmpty do throw s!"the {case.name} run has evaluation errors {run.errors}"
  let islandOf (store : Store) := islandFacts (leaseSchema ++ [inputSchema]) store (toString case.config.island)
  let start ← islandFields (islandOf case.config.initial.store)
  let final ← islandFields (islandOf run.store)
  let expect := match run.brokenProperties with
    | [] => "expect\tsafe"
    | broken => "\t".intercalate ("expect" :: "broken" :: broken)
  let logLines := run.log.map fun entry =>
    "\t".intercalate (["log", s!"writer={entry.writer}", s!"epoch={entry.epoch}", s!"tick={entry.tick}"] ++
      (if entry.payload.node == 0 then [] else [s!"payload={payloadText entry.payload}"]) ++
      (match entry.payload.input with | none => [] | some (n, seq) => [s!"input={n}/{seq}"]) ++
      handFields entry.payload.hand)
  pure ([s!"schedule\t{case.name}", s!"about\t{case.about}", ← configLine case.config, expect,
      "\t".intercalate ("steps" :: sched.steps.map renderStep),
      "\t".intercalate ("start" :: start)] ++
    (← (traceLines run.trace).mapError (s!"the {case.name} trace: " ++ ·)) ++
    ["\t".intercalate ("record" :: final)] ++ logLines ++ ["end"])

/-- A pin's name as a block name: lower case, words joined by `-`. -/
def slug (text : String) : String :=
  let spaced := String.ofList ((text.toLower.toList.filter (· ≠ '\'')).map fun c => if c.isAlphanum then c else ' ')
  "-".intercalate ((spaced.splitOn " ").filter (· ≠ ""))

/-- Each pin under its control and under its correct configuration. -/
def pinCases (pin : Pin) : List ScheduleCase :=
  [{ name := s!"{slug pin.name}/control", config := pin.config, schedule := pin.schedule,
     about := s!"the pinned counterexample of {pin.name}, under the control" },
   { name := s!"{slug pin.name}/correct", config := pin.correct, schedule := pin.schedule,
     about := s!"the pinned counterexample of {pin.name}, under its correct configuration" }]

def takeoverCases : List ScheduleCase := [
  { name := "takeover/live-lease", config := takeoverConfig, schedule := liveTakeover,
    about := "B takes the island over at its third read while A's lease is live; A's next commit is fenced" },
  { name := "takeover/cut-replica", config := takeoverConfig, schedule := cutReplica,
    about := "B's read fails before its second and its third successful read; a failed read neither counts nor resets, so B sends its takeover at its third successful read" },
  { name := "takeover/overtaken", config := takeoverConfig, schedule := overtakenTakeover,
    about := "A commits its next tick while B's takeover is in flight, so the takeover conflicts" }]

def chainCases : List ScheduleCase := [
  { name := "chain/steps-ahead", config := chainConfig, schedule := chainStepsAhead,
    about := "A stages tick 2 while tick 1's commit is pending and tick 3 before tick 2 has committed; ticks 1 and 2 commit as staged" },
  { name := "chain/conflict-keeps-chain", config := chainConfig, schedule := chainConflict,
    about := "A's wait for tick 1 times out while tick 2 is staged; tick 1 lands later, A sends it again and recognizes its own commit, and tick 2 commits as staged" },
  { name := "chain/fenced-drops-chain", config := chainConfig, schedule := chainFenced,
    about := "B takes the island over while A holds two staged ticks; A's commit of tick 2 conflicts, its resend is fenced, and A drops its world with both staged ticks" }]

def inputCases : List ScheduleCase := [
  { name := "input/applied", config := inputConfig, schedule := inputApplied,
    about := "a client input commits and the owner applies it at its due tick 2 (the committed tick 0 it read plus the delay 2)" },
  { name := "input/refused", config := inputConfig, schedule := inputRefused,
    about := "a tick overtakes an input before its commit is delivered, so the input conflicts on its stale state read and is refused" }]

def missCases : List ScheduleCase := [
  { name := "miss/store-outage", config := missCountConfig, schedule := storeOutage,
    about := "both nodes are cut after B's first read; B's failed reads keep its count, no takeover begins, and A's first commit after the outage starts B's count again" },
  { name := "miss/store-outage-counted", config := countsFailedReadsConfig, schedule := storeOutage,
    about := "the same outage under a replica that counts its failed reads: B takes the island over at its first read after the outage" }]

def replicaCases : List ScheduleCase := [
  { name := "replica/from-checkpoint", config := replicaBootstrapConfig, schedule := replicaFromCheckpoint,
    about := "B reads tick 3 as a new replica, bootstraps from the checkpoint at tick 2 and replays tick 3's op; after A commits tick 4 it replays tick 4's op from its own world" },
  { name := "replica/from-checkpoint-seed", config := seedReplicaConfig, schedule := replicaFromCheckpoint,
    about := "the same schedule under a replica that starts from the seed: tick 1's op is trimmed, so B never syncs" },
  { name := "replica/falls-behind", config := replicaBootstrapConfig, schedule := replicaFallsBehind,
    about := "B syncs to tick 1 and is cut while A commits ticks 2 to 4; once it heals the op after its tick is trimmed, so it starts again from the checkpoint at tick 4" },
  { name := "replica/after-takeover", config := replicaBootstrapConfig, schedule := replicaAfterTakeover,
    about := "B takes the island over and A drops its world; after B commits ticks 2 and 3, A reads as a new replica and bootstraps from the checkpoint at tick 2" }]

def predictionCases : List ScheduleCase := [
  { name := "prediction/still-hand", config := replicaBootstrapConfig, schedule := stillHand,
    about := "the GRAB of entity 1 lands at tick 1 and the hand pushes at ticks 2, 4 and 5, then stays still; B reads tick 8 as a new replica and bootstraps the hold table and entity 1's hand track from the checkpoint at tick 8" },
  { name := "prediction/still-hand-poses-only", config := posesOnlyConfig, schedule := stillHand,
    about := "the same schedule under a checkpoint with the poses only: B bootstraps no hold, so it does not predict entity 1 as A does" },
  { name := "prediction/takeover", config := replicaBootstrapConfig, schedule := stillHandTakeover,
    about := "after its bootstrap B takes the island over at its third read and keeps entity 1's hand track" }]

def scheduleCases : List ScheduleCase :=
  (pins ++ takeoverPins ++ chainPins ++ inputPins ++ missCountPins ++ replicaBootstrapPins ++
    replicaPredictionPins).flatMap pinCases ++
    takeoverCases ++ chainCases ++ inputCases ++ missCases ++ replicaCases ++ predictionCases

def scheduleHeader : List String := [
  "# hidama system schedules, format 1. Generated by `lake exe system-witnesses --write corpus/system-schedules-v1.txt`",
  "# from the Lean spec; do not edit. `lake exe system-witnesses` fails when this file differs from what it generates.",
  "# Fields are separated by tabs: positional fields first, then key=value fields. A reader skips line kinds and keys",
  "# it does not know; a change that breaks a reader is format 2 in a new file.",
  "# A block is one schedule under one configuration, from `schedule <name>` to `end`:",
  "#   about, config, expect safe | expect broken <property>..., steps (the model's scheduler steps), start (the stored",
  "#   record before the first step), the trace, record (the stored record after the last step), log writer= epoch=",
  "#   tick= [payload=] (one line per committed tick, in store order; payload= when the commit carried one).",
  "# config chain-depth=<n> is how many staged ticks an owner may hold that the store has not resolved; 1 is no",
  "#   speculation, the world waits for each commit. A reader must know it: a reader replays only the chain depths it",
  "#   supports and skips the other blocks.",
  "# config input-delay=<d> is the delay from the committed tick a client input reads to the tick it is due at; 0 is no",
  "#   input mechanism. A reader must know it too, and skips the blocks where it is not 0.",
  "# config counts-failed-reads=1 is the planted control whose replica counts a failed read as a miss; 0 is the model,",
  "#   where a failed read neither counts nor resets. expect broken takeoverAfterMisses marks a takeover begun before",
  "#   miss-threshold successful reads saw the island unchanged.",
  "# config checkpoint-every=<k> is replica bootstrap: the owner's tick commit at every k-th tick also writes a durable",
  "#   checkpoint of its world, in the same transaction, and the op log keeps every op after the latest checkpoint and",
  "#   op-log-window=<w> before it. 0 is no checkpoint and no replica world; a reader skips the blocks where it is not 0",
  "#   unless it replays replica syncs. replica-starts-from-seed=1 is the planted control whose new replica starts from",
  "#   the seed instead of the latest checkpoint; expect broken replicasInSync marks a read after which a replica was",
  "#   behind, or its poses were not the committed poses.",
  "# config checkpoint-poses-only=1 is the planted control whose checkpoint carries the poses only, as fork",
  "#   leaseAdoptCheckpoint writes the cube transforms and the digest; 0 is the model, where the checkpoint also carries",
  "#   the predictor state (the hold table and each held entity's hand track). expect broken replicaPredictsLikeOwner",
  "#   marks a sync or a take of the island after which a node's predictor state was not the owner's at the same tick.",
  "# Steps grab(<entity>) and push(<entity>) are a client's GRAB of an entity and a push of the hand that holds it, sent",
  "#   to the owner for its next staged tick. In a block with them, a commit, stage or log line whose tick applied hold",
  "#   ops carries hand=<op>,..., in the order the tick applied them: grab:<entity>:<pose> (the GRAB commit) or",
  "#   sample:<entity>:<value> (an accepted push). The lease rules do not read hold ops. A reader that replays replica",
  "#   syncs but not hold ops skips the blocks whose steps have grab or push.",
  "# Nodes are numbers (1 is A in the steps); owner 0 is nobody; a payload is <node>/<turn>; transactions are t1, t2, ...",
  "# per block, in begin order, refused ones included. An island is owner= epoch= expiry= tick=, or lease=absent tick=",
  "# once a release under release=resets-to-one has cleared the lease key (as fork main's leaseRelease does); start,",
  "# record, read and commit lines all write it so. The trace has a `step` line per step, then the events it caused,",
  "# in order:",
  "#   read <node> ok owner= epoch= expiry= tick= misses=   a replica's read; misses are counted up to miss-threshold",
  "#   read <node> failed misses=                          the node is cut: the read fails and the count stays",
  "#   begin <txn> <node> <op> <args> [retry=<txn>]        read the store here, the guard passed: in flight",
  "#   refused <txn> <node> <op> <args> [retry=<txn>]      the guard failed here: nothing written",
  "#   commit <txn> applied|conflict|lost committed|conflict|unknown owner= epoch= expiry= tick=",
  "#                                                       what the store did, what the node was told, the record after",
  "#   drop <txn> commit|reply                             the commit never reaches the store, or the reply never reaches the node",
  "#   reply <txn> committed|conflict|unknown received|ignored",
  "#   timeout <txn> <node>                                the node stopped waiting; the commit can still land later",
  "#   verdict <txn> fenced|own-commit lease-held=0|1      the driver's conclusion on a refused tick commit",
  "#   world <node> take epoch= applied=<payload,...> | world <node> drop",
  "#   sync <node> from= reached= committed= restarted=0|1 diverged=0|1",
  "#                                                       a replica's sync after its read: the tick it replayed from,",
  "#                                                       the tick it reached, the committed tick it read, whether it",
  "#                                                       started again, and whether its poses differ there",
  "#   predict <node> tick= restarted=0|1 matched=0|1 held=<entity>@<corrected-tick>:<base>:<sample>,...;...",
  "#                                                       a node's predictor state after its sync or its take of the",
  "#                                                       island, at the tick it reached, when it or the owner holds an",
  "#                                                       entity: each held entity's hand track (the tick of its last",
  "#                                                       correction, that sample, and the velocity samples, oldest",
  "#                                                       first), and whether it is the owner's there",
  "#   stage <node> tick= payload= unresolved=             the owner's world stepped and staged this tick; unresolved is",
  "#                                                       how many of its staged ticks the store had not resolved then",
  "# In an input block a commit, record, start or read line also carries input=<due>/<client>/<seq>, the client input row;",
  "#   a payload= is followed by input=<node>/<seq> when that committed tick applied a client input.",
  "# Ops, in netphys call order: claim me= now= ttl= (leaseClaim); commit me= epoch= prev-tick= now= ttl= [payload=]",
  "#   (leaseCommitTick); takeover me= owner= epoch= tick= now= ttl= (leaseTakeover); release me= epoch= (leaseRelease);",
  "#   input client= seq= (a client input: reads the committed tick and writes input(island, due, client, seq); not a",
  "#   lease op, so the IslandLease fold ignores it).",
  "#   retry= marks the in-call replay after a 1021: the same call, a new transaction.",
  "# A replay injects drop, lost (a 1021 that did not apply), told unknown (a 1021) and timeout; the code must produce",
  "#   refused, applied, conflict (a 1020 from read-set validation), the record after each commit, the verdicts and",
  "#   the stages."]

def scheduleText : Except String String := do
  let blocks ← scheduleCases.mapM blockLines
  pure ("\n".intercalate (scheduleHeader ++ blocks.flatten) ++ "\n")

/-- The first line where two texts differ, with both versions. -/
def firstDifference (expected actual : String) : Option (Nat × String × String) :=
  let left := expected.splitOn "\n"
  let right := actual.splitOn "\n"
  (List.range (max left.length right.length)).findSome? fun i =>
    let a := left.getD i "<end of file>"
    let b := right.getD i "<end of file>"
    if a == b then none else some (i + 1, a, b)

def schedulesPath : String := "corpus/system-schedules-v1.txt"

def generatedSchedules : IO String :=
  match scheduleText with
  | .ok text => pure text
  | .error message => throw <| IO.userError s!"the schedules file cannot be generated: {message}"

/-- The committed file is what the model generates now. -/
def schedulesCurrent : Check :=
  { label := s!"schedules file: {schedulesPath} is what the model generates", run := do
      let generated ← generatedSchedules
      unless ← System.FilePath.pathExists schedulesPath do
        throw <| IO.userError s!"{schedulesPath} is missing; write it with `lake exe system-witnesses --write {schedulesPath}`"
      let committed ← IO.FS.readFile schedulesPath
      match firstDifference generated committed with
      | none => pure s!"{scheduleCases.length} blocks, {(generated.splitOn "\n").length - 1} lines, unchanged"
      | some (line, expected, found) =>
        throw <| IO.userError s!"line {line} differs; the model gives `{expected}`, the file has `{found}`; write it with `lake exe system-witnesses --write {schedulesPath}`" }

/-- The comparison has teeth: a file with one changed line is caught. -/
def schedulesStaleControl : Check :=
  { label := "schedules file control: a file with one stale record line is caught", run := do
      let generated ← generatedSchedules
      let lines := generated.splitOn "\n"
      match lines.findIdx? (·.startsWith "record\t") with
      | none => throw <| IO.userError "the generated file has no record line"
      | some index =>
        let stale := "\n".intercalate (lines.set index (lines.getD index "" ++ "0"))
        match firstDifference generated stale with
        | some (line, _, _) => pure s!"caught at line {line}"
        | none => throw <| IO.userError "a stale line was not caught" }

end Hidama.System
