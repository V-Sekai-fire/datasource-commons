import Hidama.System.LeaseGold
import Hidama.System.Boundary
import Hidama.FlowRVSmp
import Std.Data.HashSet
/-!
# hidama — the island lease under a fault schedule

Nodes run the lease rules against one store through the guarded-commit write form. A run is a pure
function of the configuration (rules and seed data) and the schedule: a list of steps the scheduler
chose. The faults stay at the boundary — crash, partition (cut and heal), drop, and `commitUnknown` —
because FDB's serializable commit is trusted as the consensus. Reorder and delay are the scheduler's
choice of which pending event to deliver.

A node ticks its own clock, refreshes its view when it has none, and lets the node rules pick a
request: commit while it holds the lease, claim when the lease is free, expired or absent. With
replicas (`missThreshold > 0`) a node without a world reads the island on each of its ticks; a read
that sees the owner, epoch and tick of its last read is a miss, and once the misses reach the
threshold while the lease is another node's and live, the rules send a takeover. A read that fails
because the node is cut neither counts nor resets. With a speculative chain (`chainDepth > 1`) an
owner's world keeps stepping while its commit is pending: it holds up to `chainDepth` staged ticks
and sends the oldest, one commit at a time. `begin`
runs on the live store at the tick; the commit is a separate event, so other commits interleave and
the read set is validated for real. A reply that never arrives, or arrives after the node gave up
waiting, leaves the node to time out and act on a stale view — the stale writes the fence must stop.

Properties: `atMostOneWriter` (no two distinct nodes commit a tick under one island epoch),
`noUnknownCountedAsSuccess` (a node only believes commits that happened), and the history gold
(`historyAgrees`). `breadthFirst` explores a small scope exhaustively, deduplicated by state digest.

A run can record its trace (`SimConfig.record`): each step and the reads, transactions, replies,
verdicts and world changes it caused, in order. The schedules file prints it for the fork's replay.
The trace is not part of the state digest, and searches do not record.
-/
namespace Hidama.System

open Hidama.Storage (Store Txn)
open Hidama.RelEngine (Fact Rule Db)
open Hidama.IslandLease (Record)
open Hidama.FlowRVSmp (fnvOff fnvB fnvW)

/-- A hold op a tick applies, as netphysd's `WORLD_HOLD_SAMPLE` op does (fork `netphys_hand_track.h`):
    the GRAB commit, which starts the entity's hold at its pose, at rest, or a hold sample, an accepted
    push. A value is abstract: it stands for the pose, or for the push's position, velocity codes and
    rotation codes, and each op a client sends has its own. -/
inductive HandOp where
  | grab (entity pose : Nat)
  | sample (entity value : Nat)
  deriving Repr, DecidableEq

def HandOp.entity : HandOp → Nat
  | .grab entity _ => entity
  | .sample entity _ => entity

def HandOp.isGrab : HandOp → Bool
  | .grab .. => true
  | .sample .. => false

/-- One turn of an owner's world: the ops it stepped and the writes it staged, named by the node and
    that node's turn count. Each tick commit of an owner loop carries the payload of its turn, the
    client input the turn applied, if any, named by the owner node that wrote it and its sequence, and
    the hold ops the turn applied, in order: at most one push per entity, after the entity's GRAB when
    both are in the turn. -/
structure Payload where
  node  : Nat := 0
  turn  : Nat := 0
  input : Option (Nat × Nat) := none
  hand  : List HandOp := []
  deriving Repr, DecidableEq

/-- A client input committed to the durable input log: the owner node that wrote it, its per-owner
    sequence, and the tick the owner is due to apply it at (the committed tick the input read, plus
    the fixed delay). The owner node and sequence identify it across a failover. -/
structure InputEntry where
  node : Nat
  seq  : Nat
  due  : Nat
  deriving Repr, DecidableEq

/-- A client input an owner holds to apply at its due tick: it is `durable` once the owner has read
    its commit back as committed; the owner began it on the client's behalf before that. -/
structure InputHold where
  seq     : Nat
  due     : Nat
  durable : Bool := false
  deriving Repr, DecidableEq

/-- A committed tick: who wrote it, under which stored epoch, the tick it produced, and its payload. -/
structure LogEntry where
  island  : Nat
  writer  : Nat
  epoch   : Nat
  tick    : Nat
  payload : Payload := {}
  deriving Repr, DecidableEq

/-! ## The world: poses and predictor state -/

/-- The velocity samples a held entity's prediction keeps: cep `EntityPacket/Predict.lean` predicts
    through "three acked snapshots of `vel` per entity" (ticks L - 2, L - 1 and L), and the page's
    `HeldCubePrediction` and the world guest's `NetphysHandTrack` keep the same samples. -/
def predictorSamples : Nat := 3

/-- A velocity sample at rest. -/
def atRest : Nat := 0

/-- A held entity's dead-reckoning state, as `HeldCubePrediction` and `NetphysHandTrack` keep it: the
    tick of the last correction, its sample (it stands for the base position and the rotation codes),
    and the velocity samples of the `predictorSamples` ticks up to it, oldest first. -/
structure HandTrack where
  correctedTick   : Nat
  base            : Nat
  velocitySamples : List Nat
  deriving Repr, DecidableEq

/-- `grabCommitted`: the hold starts at the grab pose, with every sample at rest. -/
def HandTrack.grabCommitted (tick pose : Nat) : HandTrack :=
  { correctedTick := tick, base := pose, velocitySamples := List.replicate predictorSamples atRest }

/-- `correct`: the push's sample is the newest, and each tick since the last correction carried the
    newest velocity. The gap is capped at the sample count, as the page's `Math.min(gap, 3)` is: 0
    replaces the newest sample, 1 shifts by one, and 2 or more gives `[newest, newest, new]`. Samples
    come in tick order. -/
def HandTrack.correct (track : HandTrack) (tick sample : Nat) : HandTrack :=
  let newest := track.velocitySamples.getLastD atRest
  let carried := match min (tick - track.correctedTick) predictorSamples with
    | 0 => track.velocitySamples.dropLast
    | gap => (track.velocitySamples ++ List.replicate (gap - 1) newest).drop gap
  { correctedTick := tick, base := sample, velocitySamples := carried ++ [sample] }

/-- The predictor state: the hold table (the entities held, in entity order), each with its
    `HandTrack`. netphysd's ticks since a hold was renewed are the tick minus `correctedTick`. -/
abbrev Holds := List (Nat × HandTrack)

def setHold (holds : Holds) (entity : Nat) (track : HandTrack) : Holds :=
  holds.filter (·.1 < entity) ++ [(entity, track)] ++ holds.filter (·.1 > entity)

/-- One hold op at a tick. A push for an entity with no hold starts one at the push first, as the
    world guest's `applyHoldSample` and netphysd's `replayHoldOps` do. -/
def applyHandOp (tick : Nat) (holds : Holds) : HandOp → Holds
  | .grab entity pose => setHold holds entity (HandTrack.grabCommitted tick pose)
  | .sample entity value =>
    setHold holds entity (((holds.lookup entity).getD (HandTrack.grabCommitted tick value)).correct tick value)

def digestNat (acc : UInt64) (n : Nat) : UInt64 := fnvW acc n.toUInt64
def digestBool (acc : UInt64) (b : Bool) : UInt64 := fnvB acc (if b then 1 else 0)
def digestHandOp (acc : UInt64) : HandOp → UInt64
  | .grab entity pose => digestNat (digestNat (fnvB acc 1) entity) pose
  | .sample entity value => digestNat (digestNat (fnvB acc 2) entity) value
def digestPayload (acc : UInt64) (p : Payload) : UInt64 :=
  let acc := digestNat (digestNat acc p.node) p.turn
  let acc := match p.input with
    | none => acc
    | some (client, seq) => digestNat (digestNat (fnvB acc 3) client) seq
  match p.hand with
  | [] => acc
  | ops => ops.foldl digestHandOp (digestNat (fnvB acc 4) ops.length)
def digestHolds (acc : UInt64) (holds : Holds) : UInt64 :=
  holds.foldl (fun a (entity, track) =>
    track.velocitySamples.foldl digestNat (digestNat (digestNat (digestNat a entity) track.correctedTick) track.base))
    (digestNat acc holds.length)

/-- The world at a committed tick, as a replica keeps it and a checkpoint copies it: the poses and the
    predictor state. The poses are a digest of the payloads applied, the bodies the ops moved and not
    the ops (the model compares poses where netphysd compares the digest committed with the tick). -/
structure IslandWorld where
  tick  : Nat
  poses : UInt64
  holds : Holds := []
  deriving Repr, DecidableEq

/-- The world before the first tick. -/
def seedWorld : IslandWorld := { tick := 0, poses := fnvOff }

/-- A logged tick applied to a world: its payload moves the poses and its hold ops the predictor
    state, at its tick. -/
def IslandWorld.apply (world : IslandWorld) (entry : LogEntry) : IslandWorld :=
  { tick := entry.tick, poses := digestPayload world.poses entry.payload,
    holds := entry.payload.hand.foldl (applyHandOp entry.tick) world.holds }

/-- The owner's world at a tick: the durable log up to it, from the seed. -/
def worldAt (log : List LogEntry) (tick : Nat) : IslandWorld :=
  { (log.filter (·.tick ≤ tick)).foldl IslandWorld.apply seedWorld with tick }

/-- A tick commit an owner staged and has not resolved: the epoch and tick it commits from, and the
    payload its world stepped for it. -/
structure Attempt where
  epoch    : Nat
  prevTick : Nat
  payload  : Payload
  deriving Repr, DecidableEq

/-- A node. `worldUp` to `ahead` are an owner loop's world: whether it runs, the epoch it holds, the
    payloads it has stepped through, how many turns it stepped, its oldest unresolved attempt (the
    one it sends), and the attempts it staged behind that one, oldest first. The last two are a
    replica's: the owner, epoch and tick its last successful read saw, and its misses, counted up to
    the threshold. -/
structure NodeState where
  id       : Nat
  up       : Bool := true
  cut      : Bool := false
  now      : Nat := 0
  view     : List Fact := []
  waiting  : Bool := false
  waited   : Nat := 0
  sequence : Nat := 0
  believed : List LogEntry := []
  worldUp  : Bool := false
  epoch    : Nat := 0
  applied  : List Payload := []
  turns    : Nat := 0
  attempt  : Option Attempt := none
  ahead    : List Attempt := []
  observed : Option (Nat × Nat × Nat) := none
  misses   : Nat := 0
  /-- The harness's own tally, not the node's: the successful reads in a row that saw the island
      unchanged, up to the threshold. `takeoverAfterMisses` holds each takeover to it, so a replica
      whose `misses` counts anything else is caught. -/
  unchangedReads : Nat := 0
  /-- A replica's world under checkpoints, at the committed tick it has reached. `none` until it
      bootstraps, and again once it becomes an owner or crashes, so each node that stops owning
      starts as a new replica. -/
  replicaWorld : Option IslandWorld := none
  /-- The client inputs the owner began and has still to apply, oldest first. -/
  holds    : List InputHold := []
  /-- The owner's per-island input counter, so each input it begins has its own sequence. -/
  inputSeq : Nat := 0
  /-- The hold ops clients sent the owner for its next staged tick, in order. -/
  pendingHand : List HandOp := []

/-- The oldest unresolved attempt resolved: the next staged one becomes the one the node sends. -/
def NodeState.resolveOldest (node : NodeState) : NodeState :=
  { node with attempt := node.ahead.head?, ahead := node.ahead.tail }

/-- How a node's transaction driver treats a `commitUnknown` reply. `reread` believes nothing and
    reads the island again before it acts. `countAsSuccess` is a planted-false control: it takes its
    own transaction as applied, as spike 5027's `transactV` does (`.commitUnknown => t.destroy; pure a`).
    `replay` is fork `main`'s `leaseCommitTick`, which begins the same request again through `onError`;
    a refused tick commit is a fence verdict, so a commit that landed reads as fenced (a planted-false
    control). `replayRecognizingOwnCommit` is the proposed fix: a refused replay is its own commit when
    the lease is still the node's under that epoch and the tick is one past the commit's. -/
inductive UnknownHandling where
  | reread
  | countAsSuccess
  | replay
  | replayRecognizingOwnCommit
  deriving Repr, DecidableEq

/-- The loop around the tick commit. `noWorld` is the node of #80: it has no world, and a timeout or
    a conflict makes it read the island again. The other three run a world that steps once per turn
    before the commit, as netphysd's owner loop does, and drop it when fenced. Each takes a 1020, or a
    wait that timed out with its commit still in flight, as `LEASE_CONFLICT`, and replays a
    `commitUnknown` inside the call.
    * `netphysdToday` keeps its in-memory tick and steps again with a new payload. It recognizes its
      own commit only on a replay (#129's recognizer).
    * `recognizeAnyAttempt` is the same, but it also takes a refused first attempt as its own commit
      when the tick is one past the commit's under its epoch.
    * `resendSameAttempt` keeps the staged attempt and sends the same payload on later turns until
      the attempt resolves, without stepping, and recognizes on any attempt (the remedy on #116). -/
inductive OwnerLoop where
  | noWorld
  | netphysdToday
  | recognizeAnyAttempt
  | resendSameAttempt
  deriving Repr, DecidableEq

def OwnerLoop.runsWorld : OwnerLoop → Bool
  | .noWorld => false
  | _ => true

def OwnerLoop.recognizesFirstAttempt : OwnerLoop → Bool
  | .recognizeAnyAttempt => true
  | .resendSameAttempt => true
  | _ => false

structure SimConfig where
  program         : Program
  decisionRules   : List Rule := nodeRules
  nodeCount       : Nat := 2
  island          : Nat := 0
  ttl             : Nat := 2
  timeoutTicks    : Nat := 2
  unknownHandling : UnknownHandling := .reread
  ownerLoop       : OwnerLoop := .noWorld
  /-- Replicas: a node without a world reads the island on each of its ticks and takes a live lease
      over after this many misses. 0 is no replica: a standby waits for the TTL. -/
  missThreshold   : Nat := 0
  /-- The speculative chain: how many staged ticks an owner may hold that the store has not
      resolved. 1 is no speculation: the world waits for each commit. -/
  chainDepth      : Nat := 1
  /-- Client inputs: an input's due tick is the committed tick it read plus this delay. 0 is no input
      mechanism: a schedule's input steps do nothing and the owner applies none. -/
  inputDelay      : Nat := 0
  /-- A planted-false control: the owner applies a client input as soon as it began the input
      transaction, before it has read the commit back as durable. -/
  applyUncommittedInput : Bool := false
  /-- A planted-false control: a replica's failed read counts as a miss, so an outage of the store
      counts towards a takeover. -/
  countsFailedReads : Bool := false
  /-- Replica bootstrap: the owner's tick commit at every tick that is a multiple of this also writes
      a durable checkpoint of its world. 0 is no checkpoint, and a replica keeps no world. -/
  checkpointEvery : Nat := 0
  /-- How many ops before the latest checkpoint the op log keeps; older ops are trimmed. The ops
      after the latest checkpoint are always kept. -/
  opLogWindow     : Nat := 0
  /-- A planted-false control: a replica bootstraps from the seed (tick 0, the empty world) instead of
      the latest checkpoint. -/
  replicaStartsFromSeed : Bool := false
  /-- A planted-false control: a checkpoint carries the poses only, as fork `leaseAdoptCheckpoint`
      writes the cube transforms and the digest today, and not the predictor state. -/
  checkpointPosesOnly : Bool := false
  /-- Whether a run records its trace (`SimState.trace`), for the schedules file. Searches never do. -/
  record          : Bool := false

/-- Whether a refused replay may be read as the node's own landed commit. -/
def SimConfig.recognizesReplay (cfg : SimConfig) : Bool :=
  match cfg.ownerLoop, cfg.unknownHandling with
  | .noWorld, .replayRecognizingOwnCommit => true
  | .noWorld, _ => false
  | _, _ => true

/-- Clocks stop where the seed's tick order ends, so `plus(now, ttl)` always has an answer. -/
def SimConfig.clockLimit (cfg : SimConfig) : Nat := leaseHorizon - cfg.ttl

/-- What a driver concluded about a tick commit the guard refused: fenced out, or its own commit
    landed. `leaseHeld` is whether the stored lease was still the node's under the commit's epoch at
    that moment; `replayed` is whether the refusal came on a replay after `commitUnknown`. -/
structure FenceVerdict where
  node      : Nat
  island    : Nat
  epoch     : Nat
  fenced    : Bool
  leaseHeld : Bool
  replayed  : Bool
  deriving Repr, DecidableEq

inductive Step where
  | tick (node : Nat)
  | deliver (index : Nat)
  | drop (index : Nat)
  | crash (node : Nat)
  | recover (node : Nat)
  | cut (node : Nat)
  | heal (node : Nat)
  | unknown (index : Nat) (applied : Bool)
  | release (node : Nat)
  | input (client : Nat)
  /-- A client's GRAB of an entity, or a push of the hand that holds it, sent to the owner. -/
  | grab (entity : Nat)
  | push (entity : Nat)
  deriving Repr, DecidableEq, Inhabited

/-- What the store did with a commit that reached it. -/
inductive StoreOutcome where
  | applied
  | conflict
  | lost
  deriving Repr, DecidableEq

/-- One event of a recorded run, in the order the run made it. A transaction is named by its node
    and that node's request sequence; a refused begin has no sequence. `retry` names the request a
    begin replays after `commitUnknown`. A read and a commit carry the island's stored facts, not a
    decoded record, because a release that resets the epoch clears the lease and leaves only the
    tick; a failed read carries none. -/
inductive TraceEvent where
  | step (step : Step)
  | read (node : Nat) (island : Option (List Fact)) (misses : Nat)
  | begin (node sequence : Nat) (request : List Fact) (retry : Option Nat)
  | refused (node : Nat) (request : List Fact) (retry : Option Nat)
  | commit (node sequence : Nat) (stored : StoreOutcome) (told : ReplyOutcome) (island : List Fact)
  | dropCommit (node sequence : Nat)
  | dropReply (node sequence : Nat)
  | reply (node sequence : Nat) (told : ReplyOutcome) (received : Bool)
  | timeout (node sequence : Nat)
  | verdict (node : Nat) (fenced leaseHeld : Bool)
  | world (node : Nat) (up : Bool) (epoch : Nat) (applied : List Payload)
  | stage (node tick : Nat) (payload : Payload) (unresolved : Nat)
  /-- A replica's sync after a read: the tick it replayed from, the tick it reached, the committed
      tick, whether it started again (from the checkpoint, or the seed under the control), and
      whether it reached the committed tick with different poses. -/
  | sync (node base reached committed : Nat) (restarted diverged : Bool)
  /-- A node's predictor state after its sync or its take of the island, at the tick it reached:
      whether it started again from a checkpoint, and whether the state is the owner's there. Only
      where a hold exists. -/
  | predict (node tick : Nat) (holds : Holds) (restarted matched : Bool)

structure SimState where
  store    : Store
  nodes    : List NodeState
  island   : Nat := 0
  pending  : List Event := []
  log      : List LogEntry := []
  inputLog : List InputEntry := []
  history  : List (List Fact × Bool) := []
  errors   : List String := []
  verdicts : List FenceVerdict := []
  /-- Takeovers a replica began before `miss_threshold` successful reads saw the island unchanged. -/
  earlyTakeovers : Nat := 0
  /-- The latest durable checkpoint: the owner's world at its tick. -/
  checkpoint : Option IslandWorld := none
  /-- Replica reads after which the replica was behind, or its poses were not the committed poses. -/
  unsyncedReads : Nat := 0
  /-- The hold ops clients sent that an owner took; each op's value is its count. -/
  handOps  : Nat := 0
  /-- Syncs and takes of the island after which a node's predictor state was not the owner's. -/
  mispredictions : Nat := 0
  trace    : Array TraceEvent := #[]

namespace SimState
def node (s : SimState) (index : Nat) : NodeState := s.nodes.getD index { id := index + 1 }
def setNode (s : SimState) (index : Nat) (updated : NodeState) : SimState :=
  { s with nodes := s.nodes.set index updated }
def addError (s : SimState) (query : String) : SimState := { s with errors := s.errors ++ [query] }
/-- Appends an event when the run records its trace. -/
@[inline] def note (s : SimState) (cfg : SimConfig) (event : Unit → TraceEvent) : SimState :=
  match cfg.record with
  | true => { s with trace := s.trace.push (event ()) }
  | false => s
end SimState

def SimConfig.freeRecord (cfg : SimConfig) : Record :=
  { lease := { island := cfg.island, owner := 0, epoch := 0, expiry := 0 }, tick := 0 }

def SimConfig.initial (cfg : SimConfig) : SimState :=
  { store := storeOfFacts leaseSchema (freeIsland (toString cfg.island)), island := cfg.island,
    nodes := (List.range cfg.nodeCount).map fun index => { id := index + 1 } }

/-! ## Node decisions (rules over the node's view) -/

inductive Decision where
  | idle
  | send (request : List Fact)
  | exhausted (query : String)

def decisionDb (cfg : SimConfig) (node : NodeState) : Db :=
  let replica := match cfg.missThreshold with
    | 0 => []
    | threshold => [fact "misses" [toString node.misses], fact "miss_threshold" [toString threshold]]
  { facts := cfg.program.seed ++ node.view ++
      [fact "me" [toString node.id], fact "now" [toString node.now], fact "island" [toString cfg.island]] ++ replica,
    rules := cfg.decisionRules }

def chooseRequest (cfg : SimConfig) (node : NodeState) : Decision :=
  let db := decisionDb cfg node
  let me := toString node.id
  let now := toString node.now
  let ttl := toString cfg.ttl
  match queryAll db "send_commit" 3 with
  | none => .exhausted "send_commit"
  | some ([island, epoch, prevTick] :: _) =>
    .send [fact "req_island" [island], fact "req_commit" [me, island, epoch, prevTick, now, ttl]]
  | some _ =>
    match queryAll db "send_claim" 1 with
    | none => .exhausted "send_claim"
    | some ([island] :: _) => .send [fact "req_island" [island], fact "req_claim" [me, island, now, ttl]]
    | some _ =>
      match cfg.missThreshold with
      | 0 => .idle
      | _ =>
        match queryAll db "send_takeover" 4 with
        | none => .exhausted "send_takeover"
        | some ([island, owner, epoch, tick] :: _) =>
          .send [fact "req_island" [island], fact "req_takeover" [me, island, owner, epoch, tick, now, ttl]]
        | some _ => .idle

/-! ## Steps -/

/-- A request begun on the live store. A denial refreshes the view at once; a ready transaction
    becomes a completion event and the node waits for its reply. -/
def settleBegin (cfg : SimConfig) (s : SimState) (index : Nat) (request : List Fact) (retry : Option Nat) :
    Begin → SimState
  | .denied snapshot =>
    let node := s.node index
    let s := s.setNode index { node with view := snapshot }
    let s := { s with history := s.history ++ [(request, false)] }
    s.note cfg fun _ => .refused node.id request retry
  | .ready txn snapshot =>
    let node := s.node index
    let sequence := node.sequence + 1
    let s := s.setNode index { node with view := snapshot, waiting := true, waited := 0, sequence }
    let s := { s with pending := s.pending ++ [Event.completion node.id sequence request txn] }
    s.note cfg fun _ => .begin node.id sequence request retry
  | .exhausted query => s.addError query

/-- A fresh request (a replay goes through `replayRequest`). A takeover is checked against the
    harness's tally of the replica's unchanged reads before it begins. -/
def issue (cfg : SimConfig) (s : SimState) (index : Nat) (request : List Fact) : SimState :=
  let early := request.any (·.rel == "req_takeover") && (s.node index).unchangedReads < cfg.missThreshold
  let s := if early then { s with earlyTakeovers := s.earlyTakeovers + 1 } else s
  settleBegin cfg s index request none (begin cfg.program request s.store)

/-- Input transactions carry their trace sequence in a range above the lease transactions' so the two
    never collide in a recorded run; an input's own identity is its `req_input` client and sequence. -/
def inputEventSeq (seq : Nat) : Nat := 1000 + seq

/-- The owner begins a client input on its island: a transaction that reads the committed tick `c`
    and writes an input row due at `c + inputDelay`. The owner holds it to apply at that due tick.
    The input does not use the owner's commit wait: it carries its own sequence and no reply, and the
    owner learns its outcome when the completion reaches the store (`completeInput`). A tick that
    lands between this read and the commit makes the input conflict, so it is refused. -/
def issueInput (cfg : SimConfig) (s : SimState) (index : Nat) (client : Nat) : SimState :=
  let node := s.node index
  let seq := node.inputSeq + 1
  let island := toString cfg.island
  let request := [fact "req_island" [island], fact "req_input" [toString client, island, toString seq]]
  let due := ((recordOfStore s.store cfg.island).map (·.tick)).getD 0 + cfg.inputDelay
  match begin cfg.program request s.store with
  | .ready txn _ =>
    let s := s.setNode index { node with inputSeq := seq, holds := node.holds ++ [{ seq, due }] }
    let s := { s with pending := s.pending ++ [Event.completion node.id (inputEventSeq seq) request txn] }
    s.note cfg fun _ => .begin node.id (inputEventSeq seq) request none
  | .denied _ =>
    ({ s with history := s.history ++ [(request, false)] }).note cfg fun _ => .refused node.id request none
  | .exhausted query => s.addError query

def isTickCommit (request : List Fact) : Bool := request.any (·.rel == "req_commit")

/-- A client input transaction (its own kind of commit, not a lease op). -/
def isInput (request : List Fact) : Bool := request.any (·.rel == "req_input")

/-- The client and sequence a `req_input` names. -/
def inputOfRequest (request : List Fact) : Option (Nat × Nat) :=
  request.findSome? fun requested =>
    match requested.rel, requested.args.map String.toNat? with
    | "req_input", [some client, _, some seq] => some (client, seq)
    | _, _ => none

/-- A tick commit's hold ops as request facts of their own, which the lease rules do not read. -/
def handFacts (hand : List HandOp) : List Fact :=
  hand.map fun op =>
    match op with
    | .grab entity pose => fact "req_grab" [toString entity, toString pose]
    | .sample entity value => fact "req_sample" [toString entity, toString value]

def handOfRequest (request : List Fact) : List HandOp :=
  request.filterMap fun requested =>
    match requested.rel, requested.args.map String.toNat? with
    | "req_grab", [some entity, some pose] => some (.grab entity pose)
    | "req_sample", [some entity, some value] => some (.sample entity value)
    | _, _ => none

/-- The payload a tick commit carries; a node without a world sends none. -/
def payloadOfRequest (request : List Fact) : Payload :=
  let payload : Payload := (request.findSome? fun requested =>
    match requested.rel, requested.args.map String.toNat? with
    | "req_payload", [some node, some turn] => some { node, turn }
    | "req_payload", [some node, some turn, some inputNode, some inputSeq] =>
      some { node, turn, input := some (inputNode, inputSeq) }
    | _, _ => none).getD {}
  { payload with hand := handOfRequest request }

/-- A tick commit the guard refused. It is the node's own landed commit when the lease is still the
    node's under the commit's epoch, the tick is one past the commit's, and the driver recognizes on
    this attempt: the node then believes it, with the payload this attempt carries. Otherwise it is a
    fence verdict, and an owner loop drops its world. -/
def refusedCommit (cfg : SimConfig) (s : SimState) (index : Nat) (request : List Fact) (begun : Begin)
    (retry : Option Nat) : SimState :=
  match opOfRequest request with
  | some (.commit _ epoch prevTick _ _) =>
    let node := s.node index
    let stored := recordOfStore s.store cfg.island
    let leaseHeld := stored.any fun r => r.lease.owner == node.id && r.lease.epoch == epoch
    let landed := leaseHeld && stored.any (·.tick == prevTick + 1)
    let replayed := retry.isSome
    let recognizes := match replayed with
      | true => cfg.recognizesReplay
      | false => cfg.ownerLoop.recognizesFirstAttempt
    let ownCommit := landed && recognizes
    let s := settleBegin cfg s index request retry begun
    let s := { s with verdicts := s.verdicts ++
      [({ node := node.id, island := cfg.island, epoch, fenced := !ownCommit, leaseHeld, replayed } : FenceVerdict)] }
    let s := s.note cfg fun _ => .verdict node.id (!ownCommit) leaseHeld
    let refreshed := s.node index
    match ownCommit, cfg.ownerLoop.runsWorld with
    | true, _ =>
      s.setNode index { refreshed.resolveOldest with believed := refreshed.believed ++
        [({ island := cfg.island, writer := node.id, epoch, tick := prevTick + 1,
            payload := payloadOfRequest request } : LogEntry)] }
    | false, true =>
      let dropped := s.setNode index
        { refreshed with worldUp := false, applied := [], attempt := none, ahead := [], pendingHand := [] }
      match refreshed.worldUp with
      | true => dropped.note cfg fun _ => .world node.id false 0 []
      | false => dropped
    | false, false => s
  | _ => settleBegin cfg s index request retry begun

/-- Begin an owner's tick commit on the live store. A refused first attempt is judged at once. -/
def sendAttempt (cfg : SimConfig) (s : SimState) (index : Nat) (attempt : Attempt) : SimState :=
  let node := s.node index
  let island := toString cfg.island
  let payloadFacts := [toString attempt.payload.node, toString attempt.payload.turn] ++
    (match attempt.payload.input with
     | none => []
     | some (inputNode, inputSeq) => [toString inputNode, toString inputSeq])
  let request := [fact "req_island" [island],
    fact "req_commit" [toString node.id, island, toString attempt.epoch, toString attempt.prevTick,
      toString node.now, toString cfg.ttl],
    fact "req_payload" payloadFacts] ++ handFacts attempt.payload.hand
  let begun := begin cfg.program request s.store
  match begun with
  | .denied _ => refusedCommit cfg s index request begun none
  | _ => settleBegin cfg s index request none begun

/-- `LEASE_CONFLICT` on an owner's tick commit: the in-memory tick stays. `resendSameAttempt` keeps its
    staged attempts and sends the oldest again on its next turn; the other loops drop them and step
    again. -/
def leaseConflict (cfg : SimConfig) (node : NodeState) : NodeState :=
  match cfg.ownerLoop with
  | .resendSameAttempt => node
  | _ => { node with attempt := none, ahead := [] }

/-- A wait that gave up, with the commit possibly still in flight. A node without a world, or one
    waiting on a claim, reads the island again; an owner's tick commit takes it as `LEASE_CONFLICT`. -/
def timedOut (cfg : SimConfig) (node : NodeState) : NodeState :=
  match cfg.ownerLoop.runsWorld && node.worldUp with
  | true => leaseConflict cfg node
  | false => { node with view := [] }

/-- The client input a world applies at a tick it is about to commit, and its holds afterwards. It
    drops every hold due at or before this tick: the eligible one due at this tick is applied, and
    the rest are missed and refused. A hold is eligible once the owner has read its commit back as
    durable; under the planted control a hold is eligible as soon as the owner began it. -/
def consumeInput (cfg : SimConfig) (node : NodeState) (tick : Nat) : Option (Nat × Nat) × List InputHold :=
  let eligible (h : InputHold) : Bool := h.due == tick && (cfg.applyUncommittedInput || h.durable)
  ((node.holds.find? eligible).map (fun h => (node.id, h.seq)), node.holds.filter (·.due > tick))

/-- The world steps once more while its staged attempts are unresolved, when the chain has room: the
    new attempt commits from the tick after the last staged one, under the same epoch. At depth 1
    there is never room, so the world waits for each commit. -/
def stageBehind (cfg : SimConfig) (s : SimState) (index : Nat) : SimState :=
  let node := s.node index
  let unresolved := node.attempt.toList.length + node.ahead.length
  match node.worldUp, (node.attempt.toList ++ node.ahead).getLast?, decide (unresolved < cfg.chainDepth) with
  | true, some last, true =>
    let (input, holds) := consumeInput cfg node (last.prevTick + 2)
    let payload : Payload := { node := node.id, turn := node.turns + 1, input, hand := node.pendingHand }
    let attempt : Attempt := { epoch := last.epoch, prevTick := last.prevTick + 1, payload }
    let s := s.setNode index { node with turns := payload.turn, applied := node.applied ++ [payload],
                                         ahead := node.ahead ++ [attempt], holds, pendingHand := [] }
    s.note cfg fun _ => .stage node.id (attempt.prevTick + 1) payload unresolved
  | _, _, _ => s

/-- One turn of an owner loop. With a world the node commits a tick: with an unresolved attempt the
    world stages one more tick if the chain has room and the node sends the oldest attempt again
    (only `resendSameAttempt` keeps one between turns); with none the world steps and stages a new
    attempt at the in-memory tick. Without a world the node only claims; one fenced out of a lease
    that still names it waits for the TTL. -/
def ownerTurn (cfg : SimConfig) (s : SimState) (index : Nat) (node : NodeState) : SimState :=
  match node.worldUp, node.attempt with
  | true, some attempt => sendAttempt cfg (stageBehind cfg s index) index attempt
  | true, none =>
    match queryAll (decisionDb cfg node) "send_commit" 3 with
    | none => s.addError "send_commit"
    | some ([_, epoch, prevTick] :: _) =>
      match epoch.toNat?, prevTick.toNat? with
      | some epoch, some prevTick =>
        let (input, holds) := consumeInput cfg node (prevTick + 1)
        let payload : Payload := { node := node.id, turn := node.turns + 1, input, hand := node.pendingHand }
        let attempt : Attempt := { epoch, prevTick, payload }
        let s := s.setNode index { node with turns := payload.turn, applied := node.applied ++ [payload],
                                             attempt := some attempt, holds, pendingHand := [] }
        let s := s.note cfg fun _ => .stage node.id (prevTick + 1) payload 0
        sendAttempt cfg s index attempt
      | _, _ => s.addError "send_commit decode"
    | some _ => s.addError "a world whose view does not hold the lease"
  | false, _ =>
    match chooseRequest cfg node with
    | .send request => if isTickCommit request then s else issue cfg s index request
    | .idle => s
    | .exhausted query => s.addError query

/-- A replica's read of the island: its view becomes the stored island. A read that sees the owner,
    epoch and tick of the last one is a miss; one that sees a change starts the count again at 0. -/
def replicaRead (cfg : SimConfig) (s : SimState) (node : NodeState) : NodeState :=
  let view := islandFacts leaseSchema s.store (toString cfg.island)
  match recordOfFacts view with
  | some r =>
    let seen := (r.lease.owner, r.lease.epoch, r.tick)
    let unchanged := node.observed == some seen
    let misses := if unchanged then min (node.misses + 1) cfg.missThreshold else 0
    let unchangedReads := if unchanged then min (node.unchangedReads + 1) cfg.missThreshold else 0
    { node with view, observed := some seen, misses, unchangedReads }
  | none => { node with view }

/-- The latest checkpoint's tick; 0, the seed, before the first. -/
def SimState.checkpointTick (s : SimState) : Nat := (s.checkpoint.map (·.tick)).getD 0

/-- The op log the store keeps: every op after the latest checkpoint, and `opLogWindow` before it. -/
def SimState.retainedOps (cfg : SimConfig) (s : SimState) : List LogEntry :=
  s.log.filter fun e => e.tick + cfg.opLogWindow > s.checkpointTick

/-- The checkpoint the owner's tick commit writes at `tick`: its whole world there, the poses and the
    predictor state, so a replica that bootstraps from it predicts each held entity as the owner does
    however long ago the hand last pushed; the op log stays the tick window. Under the control it
    carries the poses only. -/
def checkpointAt (cfg : SimConfig) (log : List LogEntry) (tick : Nat) : IslandWorld :=
  match cfg.checkpointPosesOnly with
  | true => { worldAt log tick with holds := [] }
  | false => worldAt log tick

/-- Replays kept ops onto a world, one tick at a time, for at most `fuel` ticks; it stops at the first
    tick whose op the store no longer keeps. -/
def replayOps (ops : List LogEntry) : Nat → IslandWorld → IslandWorld
  | 0, world => world
  | fuel + 1, world =>
    match ops.find? (·.tick == world.tick + 1) with
    | some e => replayOps ops fuel (world.apply e)
    | none => world

/-- Where a replica's replay starts, and whether it started again: its own world while the op after
    it is kept, else the latest checkpoint (the seed, under the control). A new replica starts again. -/
def replicaBase (cfg : SimConfig) (s : SimState) (node : NodeState) : IslandWorld × Bool :=
  let start := match cfg.replicaStartsFromSeed with
    | true => seedWorld
    | false => s.checkpoint.getD seedWorld
  match node.replicaWorld with
  | some own => if own.tick + cfg.opLogWindow ≥ s.checkpointTick then (own, false) else (start, true)
  | none => (start, true)

/-- A node's world rebuilt at a committed tick as a replica's sync rebuilds it: its base, the world
    the kept ops from there to that tick give, and whether it started again. -/
def rebuildWorld (cfg : SimConfig) (s : SimState) (node : NodeState) (tick : Nat) :
    IslandWorld × IslandWorld × Bool :=
  let (base, restarted) := replicaBase cfg s node
  (base, replayOps (s.retainedOps cfg) (tick - base.tick) base, restarted)

/-- A node's predictor state against the owner's at the tick it reached: each held entity's
    `HandTrack`, and the hold table, are the ones the durable log gives there. A run where neither
    holds anything records nothing. -/
def checkPrediction (cfg : SimConfig) (s : SimState) (node : Nat) (world : IslandWorld) (restarted : Bool) :
    SimState :=
  let owner := (worldAt s.log world.tick).holds
  match world.holds.isEmpty && owner.isEmpty with
  | true => s
  | false =>
    let matched := world.holds == owner
    let s := if matched then s else { s with mispredictions := s.mispredictions + 1 }
    s.note cfg fun _ => .predict node world.tick world.holds restarted matched

/-- A replica's sync after a successful read: it replays the kept ops from its base to the committed
    tick it read, and checks its poses against the committed poses there (netphysd checks the digest
    the owner commits with the tick) and its predictor state against the owner's. A read after which
    the replica is behind or diverged is unsynced. -/
def syncReplica (cfg : SimConfig) (s : SimState) (index : Nat) : SimState :=
  let node := s.node index
  match recordOfFacts node.view with
  | none => s
  | some r =>
    let (base, world, restarted) := rebuildWorld cfg s node r.tick
    let diverged := world.tick == r.tick && world.poses != (worldAt s.log r.tick).poses
    let synced := world.tick == r.tick && !diverged
    let s := s.setNode index { node with replicaWorld := some world }
    let s := if synced then s else { s with unsyncedReads := s.unsyncedReads + 1 }
    let s := s.note cfg fun _ => .sync node.id base.tick world.tick r.tick restarted diverged
    checkPrediction cfg s node.id world restarted

def tickNode (cfg : SimConfig) (s : SimState) (index : Nat) : SimState :=
  let node := s.node index
  let clocked := { node with now := min (node.now + 1) cfg.clockLimit }
  let replica := cfg.missThreshold > 0 && !node.worldUp
  match node.up, node.waiting, node.cut with
  | false, _, _ => s.setNode index clocked
  | true, true, _ =>
    let s := stageBehind cfg (s.setNode index clocked) index
    let clocked := s.node index
    if clocked.waited + 1 ≥ cfg.timeoutTicks then
      (s.setNode index (timedOut cfg { clocked with waiting := false, waited := 0 })).note cfg fun _ =>
        .timeout node.id node.sequence
    else s.setNode index { clocked with waited := clocked.waited + 1 }
  | true, false, true =>
    let counted := match replica && cfg.countsFailedReads, clocked.observed with
      | true, some _ => { clocked with misses := min (clocked.misses + 1) cfg.missThreshold }
      | _, _ => clocked
    let s := s.setNode index counted
    match replica with
    | true => s.note cfg fun _ => .read node.id none counted.misses
    | false => s
  | true, false, false =>
    let viewed := match replica, clocked.view.isEmpty with
      | true, _ => replicaRead cfg s clocked
      | false, true => { clocked with view := islandFacts leaseSchema s.store (toString cfg.island) }
      | false, false => clocked
    let s := s.setNode index viewed
    let s := match replica with
      | true => s.note cfg fun _ => .read node.id (some viewed.view) viewed.misses
      | false => s
    let s := match replica && cfg.checkpointEvery > 0 with
      | true => syncReplica cfg s index
      | false => s
    let viewed := s.node index
    match cfg.ownerLoop.runsWorld with
    | true => ownerTurn cfg s index viewed
    | false =>
      match chooseRequest cfg viewed with
      | .idle => s
      | .send request => issue cfg s index request
      | .exhausted query => s.addError query

/-- The scheduler asks a node to give its island back; it does if its view says it holds it. An owner
    loop stops its world first. -/
def releaseNode (cfg : SimConfig) (s : SimState) (index : Nat) : SimState :=
  let node := s.node index
  match node.up && !node.cut && !node.waiting with
  | false => s
  | true =>
    match queryAll (decisionDb cfg node) "send_release" 2 with
    | none => s.addError "send_release"
    | some ([island, epoch] :: _) =>
      let s := s.setNode index
        { node with worldUp := false, applied := [], attempt := none, ahead := [], pendingHand := [] }
      let s := match node.worldUp with
        | true => s.note cfg fun _ => .world node.id false 0 []
        | false => s
      issue cfg s index [fact "req_island" [island], fact "req_release" [toString node.id, island, epoch]]
    | some _ => s

/-- Apply a commit to the store: history in store order, and the tick log with the epoch the write
    landed under (the stored epoch the transaction read, unchanged since by read-set validation). -/
def applyCommit (cfg : SimConfig) (s : SimState) (source : Nat) (request : List Fact) (after : Store) :
    SimState :=
  let history := s.history ++ [(request, true)]
  match isTickCommit request, recordOfStore s.store cfg.island, recordOfStore after cfg.island with
  | true, some before, some later =>
    let log := s.log ++ [{ island := cfg.island, writer := source, epoch := before.lease.epoch,
                           tick := later.tick, payload := payloadOfRequest request }]
    let checkpoint := match cfg.checkpointEvery with
      | 0 => s.checkpoint
      | every => if later.tick % every == 0 then some (checkpointAt cfg log later.tick) else s.checkpoint
    { s with store := after, history, log, checkpoint }
  | true, _, _ => { s.addError "tick log decode" with store := after, history }
  | false, before, _ =>
    match isInput request, inputOfRequest request, before with
    | true, some (_, seq), some b =>
      { s with store := after, history,
               inputLog := s.inputLog ++ [{ node := source, seq, due := b.tick + cfg.inputDelay }] }
    | _, _, _ => { s with store := after, history }

/-- An input transaction's completion reaches the store. It carries no reply: the owner learns the
    outcome here. An applied commit appends the durable input log and, unless the reply was a
    `commitUnknown`, marks the owner's hold durable; a conflict (a tick landed since the input read
    the committed tick) drops the hold, so the input is refused; a partitioned source or a lost
    `commitUnknown` leaves the hold begun but not durable. -/
def completeInput (cfg : SimConfig) (s : SimState) (source sequence : Nat) (request : List Fact)
    (txn : Txn) (injected : Option Bool) : SimState :=
  let index := source - 1
  let onHold (state : SimState) (change : InputHold → InputHold) (keep : InputHold → Bool) : SimState :=
    match inputOfRequest request with
    | some (_, seq) =>
      let hit (h : InputHold) : Bool := h.seq == seq
      let node := state.node index
      state.setNode index { node with holds :=
        (node.holds.map (fun h => if hit h then change h else h)).filter (fun h => !hit h || keep h) }
    | none => state
  let reached (state : SimState) (stored : StoreOutcome) (told : ReplyOutcome) : SimState :=
    state.note cfg fun _ => .commit source sequence stored told
      (islandFacts (leaseSchema ++ [inputSchema]) state.store (toString cfg.island))
  match (s.node index).cut, injected with
  | true, _ => s.note cfg fun _ => .dropCommit source sequence
  | false, some false => reached s .lost .unknown
  | false, _ =>
    match txn.commit s.store with
    | (.ok, after) =>
      let committed := applyCommit cfg s source request after
      let marked := if injected.isSome then committed else onHold committed (fun h => { h with durable := true }) (fun _ => true)
      reached marked .applied (if injected.isSome then .unknown else .committed)
    | _ => reached (onHold s id (fun _ => false)) .conflict (if injected.isSome then .unknown else .conflict)

/-- A completion reaches the store. A partitioned source loses it. `injected` is a `commitUnknown`
    fault: the commit happens or not as it says, and the node only learns `unknown`. -/
def complete (cfg : SimConfig) (s : SimState) (source sequence : Nat) (request : List Fact) (txn : Txn)
    (injected : Option Bool) : SimState :=
  if isInput request then completeInput cfg s source sequence request txn injected else
  let answer (state : SimState) (outcome : ReplyOutcome) (view : List Fact) : SimState :=
    { state with pending := state.pending ++ [.reply source sequence request outcome view] }
  let reached (state : SimState) (stored : StoreOutcome) (told : ReplyOutcome) : SimState :=
    state.note cfg fun _ => .commit source sequence stored told
      (islandFacts (leaseSchema ++ [inputSchema]) state.store (toString cfg.island))
  match (s.node (source - 1)).cut, injected with
  | true, _ => s.note cfg fun _ => .dropCommit source sequence
  | false, some false => answer (reached s .lost .unknown) .unknown []
  | false, _ =>
    match txn.commit s.store with
    | (.ok, after) =>
      let told := if injected.isSome then ReplyOutcome.unknown else .committed
      answer (reached (applyCommit cfg s source request after) .applied told) told
        (islandFacts leaseSchema after (toString cfg.island))
    | _ =>
      let told := if injected.isSome then ReplyOutcome.unknown else .conflict
      answer (reached s .conflict told) told []

/-- What a driver that takes its transaction as applied expects: the snapshot it read, with its own
    writes over it. -/
def expectedView (cfg : SimConfig) (snapshot request : List Fact) : List Fact :=
  match begin cfg.program request (storeOfFacts leaseSchema snapshot) with
  | .ready txn _ => islandFacts leaseSchema txn.view (toString cfg.island)
  | _ => snapshot

/-- The replaying drivers after a `commitUnknown` reply begin the same request again on the live store,
    as `leaseCommitTick` does through `onError`. A refused tick commit is judged by `refusedCommit`. -/
def replayRequest (cfg : SimConfig) (s : SimState) (index : Nat) (request : List Fact) (sequence : Nat) :
    SimState :=
  let begun := begin cfg.program request s.store
  match begun, isTickCommit request with
  | .denied _, true => refusedCommit cfg s index request begun (some sequence)
  | _, _ => settleBegin cfg s index request (some sequence) begun

/-- A claim or a takeover: once committed, it hands the node the island. -/
def takesIsland (request : List Fact) : Bool :=
  request.any fun requested => requested.rel == "req_claim" || requested.rel == "req_takeover"

/-- A claim or takeover committed under an owner loop: the node loads its world from the durable
    state, the log up to the tick it took, under the epoch it took, and stops being a replica. Under
    checkpoints it rebuilds its predictor state as a replica's sync does, from its own world or the
    latest checkpoint and the kept ops, and that state is checked against the owner's. -/
def takeWorld (cfg : SimConfig) (s : SimState) (index : Nat) (node : NodeState) (view : List Fact) : SimState :=
  match recordOfFacts view with
  | some r =>
    let applied := (s.log.filter (·.tick ≤ r.tick)).map (·.payload)
    let taken := (s.setNode index { node with view, worldUp := true, epoch := r.lease.epoch, attempt := none,
                                              ahead := [], applied, observed := none, misses := 0,
                                              unchangedReads := 0, replicaWorld := none, pendingHand := [] }).note cfg
      fun _ => .world node.id true r.lease.epoch applied
    match cfg.checkpointEvery with
    | 0 => taken
    | _ =>
      let (_, world, restarted) := rebuildWorld cfg s node r.tick
      checkPrediction cfg taken node.id world restarted
  | none => s.addError "claim view decode"

/-- A reply reaches its node. A down, cut or no-longer-waiting node never sees it. While it waits, a
    node's view is the snapshot its transaction read. -/
def receive (cfg : SimConfig) (s : SimState) (destination sequence : Nat) (request : List Fact)
    (outcome : ReplyOutcome) (view : List Fact) : SimState :=
  let index := destination - 1
  let node := s.node index
  match node.up && !node.cut && node.waiting && node.sequence == sequence with
  | false => s.note cfg fun _ => .reply destination sequence outcome false
  | true =>
    let s := s.note cfg fun _ => .reply destination sequence outcome true
    let settled := { node with waiting := false, waited := 0 }
    let believe (view : List Fact) : SimState :=
      let believed := match isTickCommit request, recordOfFacts view with
        | true, some r =>
          settled.believed ++ [{ island := r.lease.island, writer := node.id, epoch := r.lease.epoch,
                                 tick := r.tick, payload := payloadOfRequest request }]
        | _, _ => settled.believed
      s.setNode index { settled.resolveOldest with view, believed }
    match cfg.ownerLoop.runsWorld, outcome, cfg.unknownHandling with
    | false, .committed, _ => believe view
    | false, .unknown, .countAsSuccess => believe (expectedView cfg node.view request)
    | false, .unknown, .reread => s.setNode index { settled with view := [] }
    | false, .unknown, _ => replayRequest cfg (s.setNode index settled) index request sequence
    | false, .conflict, _ => s.setNode index { settled with view := [] }
    | true, .committed, _ =>
      match isTickCommit request, takesIsland request with
      | true, _ => believe view
      | false, true => takeWorld cfg s index settled view
      | false, false => s.setNode index { settled with view }
    | true, .unknown, _ => replayRequest cfg (s.setNode index settled) index request sequence
    | true, .conflict, _ =>
      match settled.worldUp with
      | true => s.setNode index (leaseConflict cfg settled)
      | false => s.setNode index { settled with view := [] }

def deliver (cfg : SimConfig) (s : SimState) (index : Nat) (injected : Option Bool) : SimState :=
  match takeAt s.pending index with
  | none => s
  | some (event, rest) =>
    match event, injected with
    | .completion source sequence request txn, _ =>
      complete cfg { s with pending := rest } source sequence request txn injected
    | .reply destination sequence request outcome view, none =>
      receive cfg { s with pending := rest } destination sequence request outcome view
    | .reply .., some _ => s

def updateNode (cfg : SimConfig) (s : SimState) (node : Nat) (change : NodeState → NodeState) : SimState :=
  let index := node % cfg.nodeCount
  s.setNode index (change (s.node index))

/-- A client's GRAB of an entity, or a push of the hand that holds it, reaches the owner (the node
    with a world) for its next staged tick. A GRAB replaces the entity's pending ops. A push replaces
    the entity's pending push, as a later push in one tick replaces the earlier (the gap-0 rule), so a
    tick carries one sample per entity; only an entity the owner's world holds, or is grabbing, takes
    one. With no owner, and for a push of an entity not held, the op is lost. -/
def sendHand (cfg : SimConfig) (s : SimState) (entity : Nat) (grab : Bool) : SimState :=
  match (List.range cfg.nodeCount).find? (fun i => (s.node i).worldUp) with
  | none => s
  | some index =>
    let node := s.node index
    let value := s.handOps + 1
    let held := (node.applied.flatMap (·.hand) ++ node.pendingHand).any fun op => op.isGrab && op.entity == entity
    let pending := match grab, held with
      | true, _ => some (node.pendingHand.filter (·.entity != entity) ++ [.grab entity value])
      | false, true => some (node.pendingHand.filter (fun op => op.isGrab || op.entity != entity) ++ [.sample entity value])
      | false, false => none
    match pending with
    | some pendingHand => { s.setNode index { node with pendingHand } with handOps := value }
    | none => s

def SimState.step (cfg : SimConfig) (s : SimState) (step : Step) : SimState :=
  let s := s.note cfg fun _ => .step step
  match step with
  | .tick node => tickNode cfg s (node % cfg.nodeCount)
  | .deliver index => deliver cfg s index none
  | .drop index =>
    match takeAt s.pending index with
    | some (event, rest) =>
      let s := { s with pending := rest }
      s.note cfg fun _ => match event with
        | .completion source sequence .. => .dropCommit source sequence
        | .reply destination sequence .. => .dropReply destination sequence
    | none => s
  | .crash node =>
    let crashed := (s.node (node % cfg.nodeCount))
    let s := updateNode cfg s node fun n =>
      { n with up := false, view := [], waiting := false, waited := 0, worldUp := false, applied := [], attempt := none,
               ahead := [], observed := none, misses := 0, unchangedReads := 0, replicaWorld := none,
               pendingHand := [] }
    match crashed.worldUp with
    | true => s.note cfg fun _ => .world crashed.id false 0 []
    | false => s
  | .recover node => updateNode cfg s node fun n => { n with up := true }
  | .cut node => updateNode cfg s node fun n => { n with cut := true }
  | .heal node => updateNode cfg s node fun n => { n with cut := false }
  | .unknown index applied => deliver cfg s index (some applied)
  | .release node => releaseNode cfg s (node % cfg.nodeCount)
  | .input client =>
    match cfg.inputDelay, (List.range cfg.nodeCount).find? (fun i => (s.node i).worldUp) with
    | 0, _ => s
    | _, some index => issueInput cfg s index client
    | _, none => s
  | .grab entity => sendHand cfg s entity true
  | .push entity => sendHand cfg s entity false

def SimConfig.run (cfg : SimConfig) (steps : List Step) : SimState := steps.foldl (SimState.step cfg) cfg.initial

/-! ## Properties -/

def atMostOneWriter (log : List LogEntry) : Bool :=
  log.all fun a => log.all fun b => a.island != b.island || a.epoch != b.epoch || a.writer == b.writer

/-- A node only believes commits that landed, payload included: the payload it believes at a tick is
    the payload logged at that tick. -/
def noUnknownCountedAsSuccess (s : SimState) : Bool :=
  s.nodes.all fun node => node.believed.all s.log.contains

/-- A fence verdict needs the lease to have moved: no node is told it is fenced out of an island it
    still holds. -/
def noFalseFence (s : SimState) : Bool := s.verdicts.all fun v => !v.fenced || !v.leaseHeld

/-- The owner's world has stepped through the durable log and its unresolved staged attempts, so the
    k-th committed tick is the k-th staged tick, and a hot replica that replays the log stays with it.
    Only the staged attempts are pending: the owner still resolves them, oldest first, so those that
    have landed already are the oldest. A commit whose transaction the owner destroyed is not. The
    FDB client fences a commit it gave up on with a conflicting dummy commit before it reports 1021,
    but netphysd's 5 s timeout destroys the transaction with no fence, so that commit can still land
    later or die silently (by a conflict, the 5 s version window or a recovery), and the owner learns
    neither. The owner is the node with a world under the stored lease; a stale owner is fenced on
    its next commit and drops its world. -/
def appliedMatchesLog (s : SimState) : Bool :=
  match s.nodes.any (·.worldUp) with
  | false => true
  | true =>
    let logged := s.log.map (·.payload)
    let stored := recordOfStore s.store s.island
    s.nodes.all fun node =>
      let owner := node.worldUp && stored.any fun r => r.lease.owner == node.id && r.lease.epoch == node.epoch
      let staged := (node.attempt.toList ++ node.ahead).map (·.payload)
      !owner || (List.range (staged.length + 1)).any fun landed => node.applied == logged ++ staged.drop landed

/-- The k-th committed tick is the k-th tick the owner's world staged: each logged payload is the
    payload the owner's world stepped at that position. `appliedMatchesLog` implies it; it is the
    narrower property a speculative owner that re-stages a tick breaks. -/
def committedMatchesStaged (s : SimState) : Bool :=
  let logged := s.log.map (·.payload)
  let stored := recordOfStore s.store s.island
  s.nodes.all fun node =>
    let owner := node.worldUp && stored.any fun r => r.lease.owner == node.id && r.lease.epoch == node.epoch
    !owner || (logged.zip node.applied).all fun (committed, staged) => committed == staged

/-- Every client input a committed tick applied is durable: the input the tick's payload names is in
    the durable input log, due at that tick. Because the input reads the committed tick and is due a
    fixed delay later, a correctly handled input is durable by its due tick; an owner that applies an
    input before it has read the commit back as durable breaks this, and a failover owner that
    replays the durable log would not apply that input, so the two worlds diverge. It is vacuous on a
    run with no applied inputs. -/
def inputsDurableWhenApplied (s : SimState) : Bool :=
  s.log.all fun e => match e.payload.input with
    | none => true
    | some (node, seq) => s.inputLog.any fun i => i.node == node && i.seq == seq && i.due == e.tick

/-- Every takeover a replica begins follows `miss_threshold` successful reads in a row that saw the
    island's owner, epoch and tick unchanged. A failed read neither counts nor resets, so an outage
    of the store, where every read fails, never brings a replica nearer a takeover. It is vacuous
    with no replicas. -/
def takeoverAfterMisses (s : SimState) : Bool := s.earlyTakeovers == 0

/-- After each read a replica has reached the tick it read, with the owner's committed poses there: it
    bootstraps from the latest checkpoint and replays the kept ops after it, catches up from its own
    world while the ops it needs are kept, and starts again from the checkpoint once they are not.
    `replicaPredictsLikeOwner` checks the predictor state. It is vacuous without checkpoints. -/
def replicasInSync (s : SimState) : Bool := s.unsyncedReads == 0

/-- After each sync, a bootstrap included, and each take of the island, a node's predictor state is
    the owner's at the same committed tick: the same entities held, each with the same `HandTrack`,
    so it dead-reckons each held entity as the owner does. It is vacuous without checkpoints, and
    without held entities. -/
def replicaPredictsLikeOwner (s : SimState) : Bool := s.mispredictions == 0

def SimState.safe (s : SimState) : Bool :=
  s.errors.isEmpty && atMostOneWriter s.log && noUnknownCountedAsSuccess s && noFalseFence s &&
    appliedMatchesLog s && inputsDurableWhenApplied s && takeoverAfterMisses s && replicasInSync s &&
    replicaPredictsLikeOwner s

/-- The planted-false controls must break the writer property itself, with no evaluation error. -/
def SimState.splitBrain (s : SimState) : Bool := s.errors.isEmpty && !atMostOneWriter s.log

/-- A node believes a commit that is not in the log, with no evaluation error. -/
def SimState.falseBelief (s : SimState) : Bool := s.errors.isEmpty && !noUnknownCountedAsSuccess s

/-- A node is told it is fenced out of an island it still holds, with no evaluation error. -/
def SimState.falseFence (s : SimState) : Bool := s.errors.isEmpty && !noFalseFence s

/-- The owner's world runs ahead of the durable log, with no evaluation error. -/
def SimState.aheadOfLog (s : SimState) : Bool := s.errors.isEmpty && !appliedMatchesLog s

/-- A committed tick differs from the tick the owner staged at its position, with no evaluation
    error. -/
def SimState.restaged (s : SimState) : Bool := s.errors.isEmpty && !committedMatchesStaged s

/-- A committed tick applied an input that is not durable, with no evaluation error. -/
def SimState.undurableInput (s : SimState) : Bool := s.errors.isEmpty && !inputsDurableWhenApplied s

/-- A replica began a takeover before its successful reads saw the island unchanged enough times,
    with no evaluation error. -/
def SimState.earlyTakeover (s : SimState) : Bool := s.errors.isEmpty && !takeoverAfterMisses s

/-- A replica was behind, or its poses were not the committed poses, after a read, with no evaluation
    error. -/
def SimState.replicaUnsynced (s : SimState) : Bool := s.errors.isEmpty && !replicasInSync s

/-- A node's predictor state was not the owner's after a sync or a take of the island, with no
    evaluation error. -/
def SimState.mispredicted (s : SimState) : Bool := s.errors.isEmpty && !replicaPredictsLikeOwner s

/-- Some property breaks, with no evaluation error. -/
def SimState.broken (s : SimState) : Bool := s.errors.isEmpty && !s.safe

/-- The names of the properties a state breaks. -/
def SimState.brokenProperties (s : SimState) : List String :=
  [("atMostOneWriter", atMostOneWriter s.log), ("noUnknownCountedAsSuccess", noUnknownCountedAsSuccess s),
   ("noFalseFence", noFalseFence s), ("appliedMatchesLog", appliedMatchesLog s),
   ("inputsDurableWhenApplied", inputsDurableWhenApplied s), ("takeoverAfterMisses", takeoverAfterMisses s),
   ("replicasInSync", replicasInSync s), ("replicaPredictsLikeOwner", replicaPredictsLikeOwner s)].filterMap
    fun (name, holds) => if holds then none else some name

def SimConfig.historyGold (cfg : SimConfig) (s : SimState) : Bool :=
  s.errors.isEmpty && historyAgrees cfg.freeRecord s.history s.store

def SimState.writers (s : SimState) : List Nat := (s.log.map (·.writer)).eraseDups

/-! ## Digest, harness, seeded schedules -/

def digestBytes (acc : UInt64) (bytes : List UInt8) : UInt64 := bytes.foldl fnvB (digestNat acc bytes.length)
def digestText (acc : UInt64) (text : String) : UInt64 := digestBytes acc text.toUTF8.toList
def digestFacts (acc : UInt64) (facts : List Fact) : UInt64 :=
  facts.foldl (fun a f => f.args.foldl digestText (digestText a f.rel)) (digestNat acc facts.length)
def digestStore (acc : UInt64) (store : Store) : UInt64 :=
  store.foldl (fun a kv => digestBytes (digestBytes a kv.1) kv.2) (digestNat acc store.length)
def digestWorld (acc : UInt64) (world : IslandWorld) : UInt64 :=
  let a := digestNat (digestNat acc world.tick) world.poses.toNat
  match world.holds with
  | [] => a
  | holds => digestHolds (fnvB a 1) holds
def digestLog (acc : UInt64) (entries : List LogEntry) : UInt64 :=
  entries.foldl (fun a e =>
    digestPayload (digestNat (digestNat (digestNat (digestNat a e.island) e.writer) e.epoch) e.tick) e.payload)
    (digestNat acc entries.length)
def digestNode (acc : UInt64) (n : NodeState) : UInt64 :=
  let a := digestBool (digestBool (digestBool (digestNat (digestNat acc n.id) n.now) n.up) n.cut) n.waiting
  let a := digestLog (digestFacts (digestNat (digestNat a n.waited) n.sequence) n.view) n.believed
  let a := n.applied.foldl digestPayload (digestNat (digestNat (digestBool a n.worldUp) n.epoch) n.applied.length)
  let a := digestNat a n.turns
  let digestAttempt (b : UInt64) (attempt : Attempt) : UInt64 :=
    digestPayload (digestNat (digestNat b attempt.epoch) attempt.prevTick) attempt.payload
  let a := match n.attempt with
    | none => fnvB a 0
    | some attempt => digestAttempt (fnvB a 1) attempt
  let a := match n.ahead with
    | [] => a
    | ahead => ahead.foldl digestAttempt (digestNat (fnvB a 2) ahead.length)
  let a := match n.holds with
    | [] => a
    | holds => holds.foldl
        (fun b h => digestBool (digestNat (digestNat b h.seq) h.due) h.durable)
        (digestNat (fnvB a 3) holds.length)
  let a := if n.inputSeq == 0 then a else digestNat (fnvB a 4) n.inputSeq
  let a := match n.pendingHand with
    | [] => a
    | ops => ops.foldl digestHandOp (digestNat (fnvB a 5) ops.length)
  match n.observed with
  | none => a
  | some (owner, epoch, tick) =>
    let a := digestNat (digestNat (digestNat (digestNat a owner) epoch) tick) n.misses
    let a := if n.unchangedReads == n.misses then a else digestNat (fnvB a 6) n.unchangedReads
    match n.replicaWorld with
    | none => a
    | some world => digestWorld (fnvB a 7) world
def digestEvent (acc : UInt64) : Event → UInt64
  | .completion source sequence request txn =>
    let a := digestFacts (digestNat (digestNat (fnvB acc 1) source) sequence) request
    let a := txn.overlay.foldl (fun b entry => match entry.2 with
      | some value => digestBytes (digestBytes (fnvB b 1) entry.1) value
      | none => digestBytes (fnvB b 0) entry.1) (digestStore a txn.base)
    txn.readSet.foldl digestBytes a
  | .reply destination sequence request outcome view =>
    let a := digestFacts (digestNat (digestNat (fnvB acc 2) destination) sequence) request
    let code : UInt8 := match outcome with
      | .committed => 0
      | .conflict => 1
      | .unknown => 2
    digestFacts (fnvB a code) view

def digestVerdicts (acc : UInt64) (verdicts : List FenceVerdict) : UInt64 :=
  verdicts.foldl (fun a v =>
    digestBool (digestBool (digestBool (digestNat (digestNat (digestNat a v.node) v.island) v.epoch) v.fenced)
      v.leaseHeld) v.replayed)
    (digestNat acc verdicts.length)

def SimState.digest (s : SimState) : UInt64 :=
  let a := s.nodes.foldl digestNode (digestStore fnvOff s.store)
  let a := digestNat (digestLog (s.pending.foldl digestEvent (digestNat a s.pending.length)) s.log) s.errors.length
  let a := match s.inputLog with
    | [] => a
    | entries => entries.foldl (fun b e => digestNat (digestNat (digestNat b e.node) e.seq) e.due)
        (digestNat (fnvB a 5) entries.length)
  let a := if s.earlyTakeovers == 0 then a else digestNat (fnvB a 6) s.earlyTakeovers
  let a := match s.checkpoint with
    | none => a
    | some world => digestWorld (fnvB a 8) world
  let a := if s.unsyncedReads == 0 then a else digestNat (fnvB a 9) s.unsyncedReads
  let a := if s.handOps == 0 then a else digestNat (fnvB a 10) s.handOps
  let a := if s.mispredictions == 0 then a else digestNat (fnvB a 11) s.mispredictions
  digestVerdicts a s.verdicts

/-- A configuration and the schedule it runs under (the `FlowRVSmp.Harness` pattern). -/
structure Harness where
  config   : SimConfig
  schedule : List Step

def Harness.run (h : Harness) : SimState := h.config.run h.schedule
def Harness.digest (h : Harness) : UInt64 := h.run.digest
/-- The run is a pure function of (configuration, schedule): two runs give one digest. -/
def Harness.deterministic (h : Harness) : Bool := h.run.digest == h.run.digest

/-- One weight table drives the Plausible generator and the seeded corpus alike. -/
def stepKinds : List (Nat × (Nat → Step)) := [
  (30, fun a => .tick (a % 2)),
  (40, fun a => .deliver (a % 4)),
  (4, fun a => .drop (a % 4)),
  (3, fun a => .crash (a % 2)),
  (3, fun a => .recover (a % 2)),
  (3, fun a => .cut (a % 2)),
  (3, fun a => .heal (a % 2)),
  (4, fun a => .unknown (a % 4) (a / 4 % 2 == 0)),
  (5, fun a => .release (a % 2)) ]

def stepWeightTotal : Nat := (stepKinds.map (·.1)).sum

def pickStep (roll argument : Nat) : List (Nat × (Nat → Step)) → Step
  | [] => .tick 0
  | (weight, make) :: rest => if roll < weight then make argument else pickStep (roll - weight) argument rest

/-- Draws from the `FlowRV` LCG, high bits only: the low bits of a power-of-two LCG have short
    periods (bit 0 alternates). -/
def lcgDraws (count : Nat) (seed : UInt64) : List Nat :=
  (Hidama.FlowRV.lcgStream count seed).map fun (word : UInt64) => (word >>> (24 : UInt64)).toNat

/-- A seeded schedule drawn from a weight table. -/
def seededScheduleFrom (kinds : List (Nat × (Nat → Step))) (length : Nat) (seed : UInt64) : List Step :=
  (lcgDraws length seed).map fun draw => pickStep (draw / 16 % (kinds.map (·.1)).sum) (draw % 16) kinds

def seededSchedule (length : Nat) (seed : UInt64) : List Step := seededScheduleFrom stepKinds length seed

/-! ## Small-scope exhaustive search -/

structure Budget where
  ticks    : Nat
  drops    : Nat
  crashes  : Nat
  cuts     : Nat
  unknowns : Nat
  releases : Nat
  /-- Client inputs the search may submit. 0 keeps existing scopes' state spaces unchanged. -/
  inputs   : Nat := 0
  /-- Hold ops (a GRAB or a push of entity 1) the search may send; 0 keeps existing scopes unchanged. -/
  hands    : Nat := 0
  deriving Repr, DecidableEq

def Budget.digestInto (b : Budget) (acc : UInt64) : UInt64 :=
  let acc := [b.ticks, b.drops, b.crashes, b.cuts, b.unknowns, b.releases].foldl digestNat acc
  let acc := if b.inputs == 0 then acc else digestNat (fnvB acc 7) b.inputs
  if b.hands == 0 then acc else digestNat (fnvB acc 8) b.hands

/-- The steps worth taking from a state, each with the budget left after it. -/
def enabledSteps (cfg : SimConfig) (s : SimState) (b : Budget) : List (Step × Budget) :=
  let nodes := List.range cfg.nodeCount
  let events := List.range s.pending.length
  let completions := events.filter fun k => (s.pending[k]?.map Event.isCompletion).getD false
  (if b.ticks > 0 then nodes.map fun n => (Step.tick n, { b with ticks := b.ticks - 1 }) else []) ++
  events.map (fun k => (Step.deliver k, b)) ++
  (if b.drops > 0 then events.map fun k => (Step.drop k, { b with drops := b.drops - 1 }) else []) ++
  (if b.unknowns > 0 then
    completions.flatMap fun k => [true, false].map fun applied =>
      (Step.unknown k applied, { b with unknowns := b.unknowns - 1 }) else []) ++
  nodes.flatMap (fun n =>
    let node := s.node n
    (if node.up && b.crashes > 0 then [(Step.crash n, { b with crashes := b.crashes - 1 })] else []) ++
    (if !node.up then [(Step.recover n, b)] else []) ++
    (if !node.cut && b.cuts > 0 then [(Step.cut n, { b with cuts := b.cuts - 1 })] else []) ++
    (if node.cut then [(Step.heal n, b)] else []) ++
    (if b.releases > 0 then [(Step.release n, { b with releases := b.releases - 1 })] else [])) ++
  (if b.inputs > 0 then [(Step.input 1, { b with inputs := b.inputs - 1 })] else []) ++
  (if b.hands > 0 then [Step.grab 1, Step.push 1].map ((·, { b with hands := b.hands - 1 })) else [])

structure SearchResult where
  found      : Option (List Step)
  explored   : Nat
  exhaustive : Bool

/-- Breadth-first over the schedules the budget allows, deduplicated by (state, budget) digest: the
    first hit is a shortest violating schedule. `exhaustive` means the frontier ran empty. -/
def breadthFirst (cfg : SimConfig) (bad : SimState → Bool) (budget : Budget) (stateLimit : Nat) :
    SearchResult := Id.run do
  let start := cfg.initial
  let mut seen : Std.HashSet UInt64 := ({} : Std.HashSet UInt64).insert (budget.digestInto start.digest)
  let mut frontier : Array (SimState × Budget × List Step) := #[(start, budget, [])]
  let mut explored := 1
  while !frontier.isEmpty do
    let mut next : Array (SimState × Budget × List Step) := #[]
    for (state, left, path) in frontier do
      for (step, remaining) in enabledSteps cfg state left do
        let after := state.step cfg step
        let key := remaining.digestInto after.digest
        if !seen.contains key then
          seen := seen.insert key
          explored := explored + 1
          if bad after then
            return { found := some (step :: path).reverse, explored, exhaustive := false }
          if explored ≥ stateLimit then
            return { found := none, explored, exhaustive := false }
          next := next.push (after, remaining, step :: path)
    frontier := next
  return { found := none, explored, exhaustive := true }

end Hidama.System
