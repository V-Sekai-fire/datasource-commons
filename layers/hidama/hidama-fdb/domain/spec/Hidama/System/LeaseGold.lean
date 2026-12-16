import Hidama.System.LeaseRules
import Hidama.IslandLease
/-!
# hidama — the IslandLease fold as the gold oracle for the lease rules

`IslandLease.apply` is the proved lease (`at_most_one_writer`, `stale_epoch_rejected`, …). The
rule-evaluated lease must match it exactly. `opGold` runs every op through both — the rules through
`begin` and `Txn.commit` on a store that encodes the record, the fold through `apply` — and demands
the same write decision and the same resulting record, op by op. `historyAgrees` checks a whole
simulated run: its serialized history (every denied begin and every applied commit, in store order)
folds to the final store.
-/
namespace Hidama.System

open Hidama.Storage (Store)
open Hidama.RelEngine (Fact)
open Hidama.IslandLease (Record Op)

def recordFacts (r : Record) : List Fact :=
  [fact "lease" [toString r.lease.island, toString r.lease.owner, toString r.lease.epoch,
                 toString r.lease.expiry],
   fact "state" [toString r.lease.island, toString r.tick]]

def storeOfRecord (r : Record) : Store := storeOfFacts leaseSchema (recordFacts r)

def recordOfFacts (facts : List Fact) : Option Record := do
  let lease ← facts.find? (·.rel == "lease")
  let state ← facts.find? (·.rel == "state")
  match lease.args.map String.toNat?, state.args.map String.toNat? with
  | [some island, some owner, some epoch, some expiry], [some _, some tick] =>
    some { lease := { island, owner, epoch, expiry }, tick }
  | _, _ => none

def recordOfStore (store : Store) (island : Nat) : Option Record :=
  recordOfFacts (islandFacts leaseSchema store (toString island))

/-- The request facts of a fold op, on one island. -/
def requestOfOp (island : Nat) (op : Op) : List Fact :=
  let i := toString island
  fact "req_island" [i] :: match op with
  | .claim me now ttl => [fact "req_claim" [toString me, i, toString now, toString ttl]]
  | .renew me e now ttl => [fact "req_renew" [toString me, i, toString e, toString now, toString ttl]]
  | .transfer frm dst e now ttl =>
    [fact "req_transfer" [toString frm, toString dst, i, toString e, toString now, toString ttl]]
  | .commit me e prevTick now ttl =>
    [fact "req_commit" [toString me, i, toString e, toString prevTick, toString now, toString ttl]]
  | .release me e => [fact "req_release" [toString me, i, toString e]]
  | .takeover me o e t now ttl =>
    [fact "req_takeover" [toString me, i, toString o, toString e, toString t, toString now, toString ttl]]

/-- The fold op a request stands for; `none` for anything that is not a lease op. -/
def opOfRequest (request : List Fact) : Option Op :=
  request.findSome? fun requested =>
    match requested.rel, requested.args.map String.toNat? with
    | "req_claim", [some me, some _, some now, some ttl] => some (.claim me now ttl)
    | "req_renew", [some me, some _, some e, some now, some ttl] => some (.renew me e now ttl)
    | "req_transfer", [some frm, some dst, some _, some e, some now, some ttl] =>
      some (.transfer frm dst e now ttl)
    | "req_commit", [some me, some _, some e, some p, some now, some ttl] => some (.commit me e p now ttl)
    | "req_release", [some me, some _, some e] => some (.release me e)
    | "req_takeover", [some me, some _, some o, some e, some t, some now, some ttl] =>
      some (.takeover me o e t now ttl)
    | _, _ => none

/-- The rules' verdict on one op: did it write, and the store afterwards. -/
def ruleStep (program : Program) (r : Record) (op : Op) : Bool × Store :=
  let store := storeOfRecord r
  match begin program (requestOfOp r.lease.island op) store with
  | .denied _ => (false, store)
  | .ready txn _ =>
    match txn.commit store with
    | (.ok, after) => (true, after)
    | _ => (false, store)
  | .exhausted _ => (false, [])

/-- One op agrees when both sides make the same write decision and reach the same record. -/
def stepAgrees (program : Program) (r : Record) (op : Op) : Bool :=
  let (ruleWrote, after) := ruleStep program r op
  let (foldRecord, foldWrote) := IslandLease.apply r op
  ruleWrote == foldWrote && recordOfStore after r.lease.island == some foldRecord

/-- Exact op-by-op differential of the rules against the fold. -/
def opGold (program : Program) (start : Record) (ops : List Op) : Bool :=
  (ops.foldl (fun (state : Bool × Record) op =>
    (state.1 && stepAgrees program state.2 op, IslandLease.applyOp state.2 op)) (true, start)).1

/-- The rules' own run (store to store), for properties stated on the rule-evaluated lease. -/
def ruleRun (program : Program) (start : Record) (ops : List Op) : List (Option Record) :=
  (ops.foldl (fun (state : Option Record × List (Option Record)) op =>
    match state.1 with
    | some r =>
      let after := recordOfStore (ruleStep program r op).2 r.lease.island
      (after, state.2 ++ [after])
    | none => (none, state.2 ++ [none])) (some start, [])).2

/-- The stored epoch never decreases along the rule-evaluated run, release included, and the
    run never loses its lease record. -/
def ruleEpochMonotone (program : Program) (start : Record) (ops : List Op) : Bool :=
  (((ruleRun program start ops).foldl (fun (state : Bool × Nat) after =>
    match after with
    | some r => (state.1 && state.2 ≤ r.lease.epoch, r.lease.epoch)
    | none => (false, state.2)) (true, start.lease.epoch))).1

/-- A serialized history agrees with the fold when every denied begin is a fold non-write, every
    applied commit is a fold write, and the fold ends at the final store's record. -/
def historyAgrees (start : Record) (history : List (List Fact × Bool)) (final : Store) : Bool :=
  let (agrees, r) := history.foldl (fun (state : Bool × Record) entry =>
    match opOfRequest entry.1 with
    | none => state
    | some op =>
      (state.1 && IslandLease.writes state.2 op == entry.2,
       if entry.2 then IslandLease.applyOp state.2 op else state.2)) (true, start)
  agrees && recordOfStore final start.lease.island == some r

end Hidama.System
