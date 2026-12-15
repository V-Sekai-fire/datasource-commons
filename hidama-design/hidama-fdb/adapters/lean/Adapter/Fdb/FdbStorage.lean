/-
  FdbStorage.lean — the production adapter for the FDB-shaped Storage port.

  @[extern] bindings over the adapters/c/fdb_shim C ABI plus an ergonomic IO API that
  mirrors the pure model in domain/spec/Hidama/Storage.lean: open → db; begin; get;
  set; clear; getRange(lo,hi); atomicAdd; commit → CommitResult. FDB errors are
  mapped faithfully (1020 → conflict, 1021 → commitUnknown); 1021 is never
  silently retried because its outcome is genuinely unknown.

  Every key/value argument is declared `@&` (borrowed): Lean keeps ownership and
  frees it, the C glue never decrefs, so the surface is leak-free in a tight loop.
-/

namespace Hidama.Adapter.Fdb

/-- Commit outcome, mirroring `Hidama.CommitResult` from the port spec. -/
inductive CommitResult
  | ok
  | conflict
  | commitUnknown
  deriving DecidableEq, Repr, Inhabited

/-- FDB error numbers this adapter interprets rather than surfaces. -/
def errNotCommitted : UInt32 := 1020
def errCommitUnknown : UInt32 := 1021

/-- Process-wide init: select API version, set up and spin the network thread. -/
@[extern "l_fs_init"]
opaque fsInit : IO UInt32

/-- Open a database from a cluster file; yields `(fdbErr, dbHandle)`. -/
@[extern "l_fs_open"]
opaque fsOpen : @& String → IO (UInt32 × USize)

/-- Close a database handle and free it. -/
@[extern "l_fs_close"]
opaque fsClose : USize → IO Unit

/-- Begin a transaction on a db handle; yields `(fdbErr, txnHandle)`. -/
@[extern "l_fs_txn_begin"]
opaque fsTxnBegin : USize → IO (UInt32 × USize)

/-- Commit the transaction (blocks until durable). -/
@[extern "l_fs_txn_commit"]
opaque fsTxnCommit : USize → IO UInt32

/-- Reset a transaction for reuse; the next read takes a fresh read version. -/
@[extern "l_fs_txn_reset"]
opaque fsTxnReset : USize → IO Unit

/-- Destroy a transaction handle and free it. -/
@[extern "l_fs_txn_destroy"]
opaque fsTxnDestroy : USize → IO Unit

/-- Read a key; yields `(fdbErr, present, value)`. -/
@[extern "l_fs_get"]
opaque fsGet : USize → @& ByteArray → IO (UInt32 × UInt32 × ByteArray)

/-- Stage a `key := val` write. -/
@[extern "l_fs_set"]
opaque fsSet : USize → @& ByteArray → @& ByteArray → IO UInt32

/-- Stage a clear of `key`. -/
@[extern "l_fs_clear"]
opaque fsClear : USize → @& ByteArray → IO UInt32

/-- Stage a server-side atomic ADD of `delta` into `key` (little-endian). -/
@[extern "l_fs_atomic_add"]
opaque fsAtomicAdd : USize → @& ByteArray → @& ByteArray → IO UInt32

/-- Range read over `[lo, hi)`; yields `(fdbErr, more, pairs)`. `limit` 0 = unlimited. -/
@[extern "l_fs_get_range"]
opaque fsGetRange : USize → @& ByteArray → @& ByteArray → UInt32 →
  IO (UInt32 × UInt32 × Array (ByteArray × ByteArray))

/-- Throw with the FDB error number when a shim call did not return 0. -/
def expectOk (what : String) (e : UInt32) : IO Unit :=
  if e != 0 then throw (IO.userError s!"{what} failed: fdb error {e}") else pure ()

/-- Bring up the client network thread once per process. -/
def initClient : IO Unit := do
  expectOk "fs_init" (← fsInit)

structure Db where
  handle : USize

structure Txn where
  handle : USize

def Db.open (clusterFile : String) : IO Db := do
  let (e, h) ← fsOpen clusterFile
  expectOk "fs_open" e
  pure { handle := h }

def Db.close (db : Db) : IO Unit := fsClose db.handle

def Db.begin (db : Db) : IO Txn := do
  let (e, h) ← fsTxnBegin db.handle
  expectOk "fs_txn_begin" e
  pure { handle := h }

def Txn.get (t : Txn) (key : ByteArray) : IO (Option ByteArray) := do
  let (e, present, val) ← fsGet t.handle key
  expectOk "fs_get" e
  pure (if present == 1 then some val else none)

def Txn.set (t : Txn) (key val : ByteArray) : IO Unit := do
  expectOk "fs_set" (← fsSet t.handle key val)

def Txn.clear (t : Txn) (key : ByteArray) : IO Unit := do
  expectOk "fs_clear" (← fsClear t.handle key)

def Txn.atomicAdd (t : Txn) (key delta : ByteArray) : IO Unit := do
  expectOk "fs_atomic_add" (← fsAtomicAdd t.handle key delta)

/-- Returns the pairs in `[lo, hi)` and a `more` flag (true = batch truncated). -/
def Txn.getRange (t : Txn) (lo hi : ByteArray) (limit : UInt32 := 0) :
    IO (Array (ByteArray × ByteArray) × Bool) := do
  let (e, more, pairs) ← fsGetRange t.handle lo hi limit
  expectOk "fs_get_range" e
  pure (pairs, more == 1)

/--
An opaque scan continuation. `none` once the range is drained; otherwise the *exclusive*
lower bound to resume the scan from (the last key seen + `0x00`). It is plain bytes, so a
different stateless instance can resume the same scan — the Record-Layer cursor.
-/
abbrev Cursor := Option ByteArray

/--
One batch of `[lo, hi)` (capped by `limit`): the pairs plus a `Cursor`. When FDB reports
`more` (the 5 s / 10 MB envelope, or the row `limit`), the cursor is `some (lastKey ++ 0x00)`,
the key to resume from; otherwise `none`. No snapshot read / GRV cache (strict serializability).
-/
def Txn.scanBatch (t : Txn) (lo hi : ByteArray) (limit : UInt32 := 0) :
    IO (Array (ByteArray × ByteArray) × Cursor) := do
  let (pairs, more) ← t.getRange lo hi limit
  let cur : Cursor := if more && pairs.size > 0 then some ((pairs[pairs.size - 1]!.1).push 0) else none
  pure (pairs, cur)

/--
Drain `[lo, hi)` across every batch, resuming from each `Cursor` (last key + `0x00`) until
FDB reports no more. Each underlying call is one batch inside the transaction's limits, so a
scan of any size stays within the 5 s / 10 MB envelope.
-/
partial def Txn.scanAll (t : Txn) (lo hi : ByteArray) (limit : UInt32 := 0)
    (acc : Array (ByteArray × ByteArray) := #[]) : IO (Array (ByteArray × ByteArray)) := do
  let (pairs, cur) ← t.scanBatch lo hi limit
  let acc := acc ++ pairs
  match cur with
  | some nxt => t.scanAll nxt hi limit acc
  | none => pure acc

/-- Commit, mapping FDB's retcode to the port's three-valued outcome. -/
def Txn.commit (t : Txn) : IO CommitResult := do
  let e ← fsTxnCommit t.handle
  if e == 0 then pure .ok
  else if e == errNotCommitted then pure .conflict
  else if e == errCommitUnknown then pure .commitUnknown
  else throw (IO.userError s!"fs_txn_commit failed: fdb error {e}")

def Txn.reset (t : Txn) : IO Unit := fsTxnReset t.handle
def Txn.destroy (t : Txn) : IO Unit := fsTxnDestroy t.handle

/--
Run `body` in a transaction and commit, retrying only on `conflict` (1020) with a
fresh read version, capped at `maxAttempts`. `commitUnknown` (1021) is returned as
is — never retried, since replaying it could double-apply. Yields the final outcome
and the number of conflict retries taken.
-/
def Db.transact (db : Db) (maxAttempts : Nat := 5) (body : Txn → IO Unit) :
    IO (CommitResult × Nat) := do
  let t ← db.begin
  let res ← go t (Nat.max 1 maxAttempts) 0 body
  t.destroy
  pure res
where
  go (t : Txn) : Nat → Nat → (Txn → IO Unit) → IO (CommitResult × Nat)
    | 0, retries, _ => pure (.conflict, retries)
    | fuel + 1, retries, body => do
      body t
      match ← t.commit with
      | .ok => pure (.ok, retries)
      | .commitUnknown => pure (.commitUnknown, retries)
      | .conflict =>
        if fuel == 0 then pure (.conflict, retries)
        else do t.reset; go t fuel (retries + 1) body

end Hidama.Adapter.Fdb
