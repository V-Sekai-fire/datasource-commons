import Hidama.System.GuardedCommit
/-!
# hidama — the island lease as rules over facts

The island lease of `IslandLease.lean` written in the logic language: claim, renew, transfer, the
per-tick commit, release and the fenced takeover, each a guard plus a fact delta for the
guarded-commit write form. The fence `owner == me ∧ epoch == e` is a join: the request's owner and
epoch must match the stored lease. The claim follows the fork's `leaseClaim`: it is refused while
another owner's lease is live, and the expiry is checked against the claimant's tick. The takeover
does not wait for the expiry: it joins the owner, epoch and tick the replica read with the stored ones
and bumps the epoch. Tick order (`succ`, `lt`, `num`) and node inequality (`neq`) are seed facts,
because the engine has no arithmetic builtin.

Three planted-false variants exist for the controls: `Fence.removed` drops the fence from every owner
write, `ReleaseMode.resetsToOne` clears the lease on release as fork `main`'s `leaseRelease` does, so
the next claim restarts at epoch 1, and `TakeoverMode.keepsEpoch` takes the lease over under the old
owner's epoch.

The node decision rules are data too: which request a node sends from its view of the island.
-/
namespace Hidama.System

open Hidama.RelEngine (Fact Rule)

inductive Fence where
  | ownerAndEpoch
  | removed
  deriving Repr, DecidableEq

inductive ReleaseMode where
  | monotone
  | resetsToOne
  deriving Repr, DecidableEq

inductive TakeoverMode where
  | bumpsEpoch
  | keepsEpoch
  deriving Repr, DecidableEq

/-- `lease(island, owner, epoch, expiry)` and `state(island, tick)`; owner 0 is nobody. -/
def leaseSchema : List Schema := [{ rel := "lease", arity := 4 }, { rel := "state", arity := 2 }]

/-- `succ`, `num` and `lt` over `0 … horizon`. -/
def tickOrder (horizon : Nat) : List Fact :=
  (List.range horizon).map (fun n => fact "succ" [toString n, toString (n + 1)]) ++
  (List.range (horizon + 1)).map (fun n => fact "num" [toString n]) ++
  (List.range (horizon + 1)).flatMap (fun a =>
    ((List.range (horizon + 1)).filter (a < ·)).map (fun b => fact "lt" [toString a, toString b]))

/-- `neq` over the node ids `0 … count` (0 is nobody). -/
def nodeInequality (count : Nat) : List Fact :=
  (List.range (count + 1)).flatMap (fun a =>
    ((List.range (count + 1)).filter (· != a)).map (fun b => fact "neq" [toString a, toString b]))

def plusRules : List Rule := [
  clause (positive "plus" ["A", "0", "A"]) [positive "num" ["A"]],
  clause (positive "plus" ["A", "B1", "C1"])
    [positive "succ" ["B", "B1"], positive "plus" ["A", "B", "C"], positive "succ" ["C", "C1"]] ]

def hasLeaseRule : Rule := clause (positive "has_lease" ["I"]) [positive "lease" ["I", "O", "E", "X"]]

/-- The fence as a join, with the variables that name the stored owner and epoch. -/
def fencedLease : Fence → String → String → Atom × String × String
  | .ownerAndEpoch, me, epoch => (positive "lease" ["I", me, epoch, "X"], me, epoch)
  | .removed, _, _ => (positive "lease" ["I", "Owner", "Epoch", "X"], "Owner", "Epoch")

def transactionRules (fence : Fence) (release : ReleaseMode) (takeover : TakeoverMode) : List Rule :=
  let (renewLease, renewOwner, renewEpoch) := fencedLease fence "Me" "E0"
  let (transferLease, _, transferEpoch) := fencedLease fence "From" "E0"
  let (commitLease, commitOwner, commitEpoch) := fencedLease fence "Me" "E0"
  let (releaseLease, _, releaseEpoch) := fencedLease fence "Me" "E0"
  let tombstone := match release with
    | .monotone => [clause (positive "assert_lease" ["I", "0", "E1", "0"]) [positive "release" ["I", "E1"]]]
    | .resetsToOne => []
  let (takeoverEpoch, bump) := match takeover with
    | .bumpsEpoch => ("E1", [positive "succ" ["E0", "E1"]])
    | .keepsEpoch => ("E0", [])
  plusRules ++ [hasLeaseRule,
    clause (positive "held_by_other" ["I", "Me", "Now"])
      [positive "lease" ["I", "O", "E", "X"], positive "neq" ["O", "Me"], positive "lt" ["Now", "X"]],
    clause (positive "read" ["lease", "I"]) [positive "req_island" ["I"]],
    clause (positive "read" ["state", "I"]) [positive "req_island" ["I"]],
    clause (positive "claim" ["I", "Me", "E1", "X1"])
      [positive "req_claim" ["Me", "I", "Now", "Ttl"], positive "lease" ["I", "O", "E", "X"],
       negative "held_by_other" ["I", "Me", "Now"], positive "succ" ["E", "E1"],
       positive "plus" ["Now", "Ttl", "X1"]],
    clause (positive "claim" ["I", "Me", "1", "X1"])
      [positive "req_claim" ["Me", "I", "Now", "Ttl"], negative "has_lease" ["I"],
       positive "plus" ["Now", "Ttl", "X1"]],
    clause (positive "renew" ["I", renewOwner, renewEpoch, "X1"])
      [positive "req_renew" ["Me", "I", "E0", "Now", "Ttl"], renewLease, positive "plus" ["Now", "Ttl", "X1"]],
    clause (positive "transfer" ["I", "To", "E1", "X1"])
      [positive "req_transfer" ["From", "To", "I", "E0", "Now", "Ttl"], transferLease,
       positive "succ" [transferEpoch, "E1"], positive "plus" ["Now", "Ttl", "X1"]],
    clause (positive "commit" ["I", commitOwner, commitEpoch, "X1", "T1"])
      [positive "req_commit" ["Me", "I", "E0", "P", "Now", "Ttl"], commitLease, positive "state" ["I", "P"],
       positive "succ" ["P", "T1"], positive "plus" ["Now", "Ttl", "X1"]],
    clause (positive "release" ["I", "E1"])
      [positive "req_release" ["Me", "I", "E0"], releaseLease, positive "succ" [releaseEpoch, "E1"]],
    clause (positive "takeover" ["I", "Me", takeoverEpoch, "X1"])
      ([positive "req_takeover" ["Me", "I", "O", "E0", "T", "Now", "Ttl"], positive "lease" ["I", "O", "E0", "X"],
        positive "state" ["I", "T"], positive "neq" ["O", "Me"]] ++ bump ++ [positive "plus" ["Now", "Ttl", "X1"]]),
    clause (positive "ok" ["I"]) [positive "claim" ["I", "Me", "E", "X"]],
    clause (positive "ok" ["I"]) [positive "renew" ["I", "O", "E", "X"]],
    clause (positive "ok" ["I"]) [positive "transfer" ["I", "To", "E", "X"]],
    clause (positive "ok" ["I"]) [positive "commit" ["I", "O", "E", "X", "T"]],
    clause (positive "ok" ["I"]) [positive "release" ["I", "E"]],
    clause (positive "ok" ["I"]) [positive "takeover" ["I", "Me", "E", "X"]],
    clause (positive "assert_lease" ["I", "Me", "E", "X"]) [positive "claim" ["I", "Me", "E", "X"]],
    clause (positive "assert_lease" ["I", "O", "E", "X"]) [positive "renew" ["I", "O", "E", "X"]],
    clause (positive "assert_lease" ["I", "To", "E", "X"]) [positive "transfer" ["I", "To", "E", "X"]],
    clause (positive "assert_lease" ["I", "O", "E", "X"]) [positive "commit" ["I", "O", "E", "X", "T"]],
    clause (positive "assert_lease" ["I", "Me", "E", "X"]) [positive "takeover" ["I", "Me", "E", "X"]],
    clause (positive "assert_state" ["I", "T"]) [positive "commit" ["I", "O", "E", "X", "T"]],
    clause (positive "retract_lease" ["I"]) [positive "release" ["I", "E"]] ] ++ tombstone

/-- The largest tick the seed facts order. Node clocks stop below it (`SimConfig.clockLimit`). -/
def leaseHorizon : Nat := 24

/-- The highest node id the seed facts know (`neq`). -/
def leaseNodeLimit : Nat := 3

def leaseSeed : List Fact := tickOrder leaseHorizon ++ nodeInequality leaseNodeLimit

def leaseProgram (fence : Fence := .ownerAndEpoch) (release : ReleaseMode := .monotone)
    (takeover : TakeoverMode := .bumpsEpoch) : Program :=
  { schema := leaseSchema, rules := transactionRules fence release takeover, seed := leaseSeed }

/-- What a node sends, from its view of the island (`lease`/`state` facts) plus `me`, `now`,
    `island`: commit while it holds the lease, claim when the lease is free, expired or absent,
    and release when the scheduler asks an owner to. -/
def nodeRules : List Rule := [hasLeaseRule,
  clause (positive "live" ["I", "Now"]) [positive "lease" ["I", "O", "E", "X"], positive "lt" ["Now", "X"]],
  clause (positive "send_commit" ["I", "E", "P"])
    [positive "me" ["Me"], positive "lease" ["I", "Me", "E", "X"], positive "state" ["I", "P"]],
  clause (positive "send_claim" ["I"])
    [positive "me" ["Me"], positive "lease" ["I", "O", "E", "X"], positive "neq" ["O", "Me"],
     positive "now" ["Now"], negative "live" ["I", "Now"]],
  clause (positive "send_claim" ["I"]) [positive "island" ["I"], negative "has_lease" ["I"]],
  clause (positive "send_release" ["I", "E"]) [positive "me" ["Me"], positive "lease" ["I", "Me", "E", "X"]] ]

/-- A replica takes a live lease over from another node once its reads saw the owner, epoch and tick
    unchanged `miss_threshold` times in a row. The node keeps the count (`misses`). -/
def sendTakeoverRule : Rule :=
  clause (positive "send_takeover" ["I", "O", "E", "T"])
    [positive "me" ["Me"], positive "lease" ["I", "O", "E", "X"], positive "neq" ["O", "Me"],
     positive "neq" ["O", "0"], positive "now" ["Now"], positive "live" ["I", "Now"], positive "state" ["I", "T"],
     positive "misses" ["M"], positive "miss_threshold" ["N"], negative "lt" ["M", "N"]]

/-- The node rules of a replica: the merged rules and the takeover. -/
def replicaNodeRules : List Rule := nodeRules ++ [sendTakeoverRule]

/-- A client input row: `input(island, due, client, seq)`. One key per island, so a second pending
    input overwrites the first until the owner consumes it. -/
def inputSchema : Schema := { rel := "input", arity := 4 }

/-- A client input as rules. The input reads the committed tick (`state`, tracked like the lease
    reads), so a tick that lands between its read and its commit invalidates its read set and the
    input conflicts — it is refused. It writes `input(I, C + delay, Client, Seq)`, its due tick a
    fixed delay past the tick it read. It is not a lease op, so the IslandLease fold ignores it. -/
def inputRules (delay : Nat) : List Rule := [
  clause (positive "read" ["input", "I"]) [positive "req_input" ["Client", "I", "Seq"]],
  clause (positive "ok" ["I"]) [positive "req_input" ["Client", "I", "Seq"], positive "state" ["I", "C"]],
  clause (positive "assert_input" ["I", "Due", "Client", "Seq"])
    [positive "req_input" ["Client", "I", "Seq"], positive "state" ["I", "C"],
     positive "plus" ["C", toString delay, "Due"]] ]

/-- The lease program plus the client-input relation and rules, for the input witnesses. The existing
    configurations keep `leaseProgram` (no input relation), so their stores and digests are unchanged. -/
def inputProgram (delay : Nat) (fence : Fence := .ownerAndEpoch) (release : ReleaseMode := .monotone)
    (takeover : TakeoverMode := .bumpsEpoch) : Program :=
  { schema := leaseSchema ++ [inputSchema], rules := transactionRules fence release takeover ++ inputRules delay,
    seed := leaseSeed }

/-- The free island: owner 0, epoch 0, expiry 0, tick 0 (the fold's free record). -/
def freeIsland (island : String) : List Fact :=
  [fact "lease" [island, "0", "0", "0"], fact "state" [island, "0"]]

end Hidama.System
