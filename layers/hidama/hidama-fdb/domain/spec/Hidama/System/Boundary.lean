import Hidama.Storage
import Hidama.RelEngine
/-!
# hidama — device events at the boundary

Everything that crosses the boundary between a node and the store is an event the scheduler
delivers, delays, reorders or drops: a completion carries a node's begun transaction to the store,
and a reply carries the outcome back. A node's tick reaches it as the fact `now(T)`. Picking which
pending event goes next is the scheduler's choice, so reorder and delay need no extra fault.
-/
namespace Hidama.System

open Hidama.RelEngine (Fact)

inductive ReplyOutcome where
  | committed
  | conflict
  | unknown
  deriving Repr, DecidableEq

inductive Event where
  /-- A begun transaction on its way to the store. -/
  | completion (source sequence : Nat) (request : List Fact) (txn : Storage.Txn)
  /-- The store's answer on its way back, with the island's facts after a commit. -/
  | reply (destination sequence : Nat) (request : List Fact) (outcome : ReplyOutcome) (view : List Fact)

/-- Take the event at `index` (modulo the pending count), so every index names a pending event. -/
def takeAt : List Event → Nat → Option (Event × List Event)
  | [], _ => none
  | pending, index =>
    let position := index % pending.length
    match pending[position]? with
    | some event => some (event, pending.eraseIdx position)
    | none => none

def Event.isCompletion : Event → Bool
  | .completion .. => true
  | .reply .. => false

end Hidama.System
