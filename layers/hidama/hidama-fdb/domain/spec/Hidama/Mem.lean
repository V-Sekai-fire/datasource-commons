import Hidama.Types
import Hidama.Storage
/-!
# hidama — MemStorage (in-memory `Storage` instantiation, spec)

MemStorage is the cluster-free instantiation of the `Storage` port (RFD: *Architecture — ports &
adapters*). It is the *same* committed-store and transaction model as `Hidama.Storage`, reused
so core/algebra tests are deterministic without an FDB cluster. We add only the batch-of-ops
runner and the contract scenarios; the ordering and commit semantics come from the port itself.
-/

namespace Hidama.Mem
open Hidama.Storage

/-- The in-memory store is exactly the `Storage` committed store. -/
abbrev MemStorage := Store

/-- The concrete empty store. -/
def MemStorage.empty : MemStorage := []

/-- One transactional op — the `set`/`clear` surface of the contract. -/
inductive Op
  | set (k : Key) (v : Val)
  | clear (k : Key)

def Op.step (t : Txn) : Op → Txn
  | .set k v => t.set k v
  | .clear k => t.clear k

/-- Helper: run a sequence of ops inside one transaction, then commit against the live store. -/
def runCommit (s : MemStorage) (ops : List Op) : CommitResult × MemStorage :=
  (ops.foldl Op.step (txnBegin s)).commit s

/-- Keys are strictly ascending along the list, by the contract's own key order. -/
def sortedByKey : List (Key × Val) → Bool
  | []             => true
  | [_]            => true
  | a :: b :: rest => keyLt a.1 b.1 && sortedByKey (b :: rest)

def kA : Key := [0x01]
def vA : Val := [0xAA]

/-- Round-trip through a commit: the batch commits `ok`, and a *fresh* transaction on the committed
    store reads the value back — MemStorage honoring the Storage contract end to end. -/
theorem commit_roundtrip :
    (runCommit MemStorage.empty [Op.set kA vA]).1 = CommitResult.ok
      ∧ (txnBegin (runCommit MemStorage.empty [Op.set kA vA]).2).get kA = some vA := by
  decide

/-- A transaction that writes three keys out of order. -/
def demoTxn : Txn :=
  (((txnBegin MemStorage.empty).set [0x03] [0x33]).set [0x01] [0x11]).set [0x02] [0x22]

/-- getRange returns entries in ascending key order despite the out-of-order writes. -/
theorem getRange_is_sorted :
    sortedByKey (demoTxn.getRange [0x00] [0xFF]) = true := by decide

theorem getRange_eq :
    demoTxn.getRange [0x00] [0xFF]
      = [([0x01], [0x11]), ([0x02], [0x22]), ([0x03], [0x33])] := by decide

end Hidama.Mem
