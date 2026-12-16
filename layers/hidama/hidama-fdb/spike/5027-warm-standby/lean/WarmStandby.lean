/-
  SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>
  SPDX-License-Identifier: MIT

  WarmStandby.lean — spike 5027, the warm-standby CORRECTNESS core in Lean, driving a real
  scratch FoundationDB through the repo's own `FdbStorage` C-ABI adapter (the same seam the
  record layer uses). The oracle-language transcription of the Python spike: it machine-checks
  the invariants the warm standby rests on, against live FDB transactions.

  The latency numbers (detect/claim/resume ms, the heartbeat sweep) stay in the Python harness
  (sibling dir) — a benchmark, not an invariant, and they need real multi-process SIGKILL timing.
  What MUST be checked is the correctness crux, and that is here:

    0. epoch-fence has no window  - two threads race a stale-epoch and a current-epoch commit on
                                    the same tick; exactly one writes, forever (serializable CAS).
    1. deterministic resume       - a survivor that claims (epoch bump) and resumes from the
                                    FDB-durable state produces a digest bit-identical to the
                                    un-interrupted baseline.
    2. stale / returning owner    - a superseded owner (lower epoch) cannot write and steps down.

  The sim is deterministic fixed-point integers (no Float), so "bit-identical" is exact.
-/
import FdbStorage
open Hidama.Adapter.Fdb

namespace Spike5027

/-! ## bytes -/

def u64be (n : UInt64) : ByteArray := Id.run do
  let mut a := ByteArray.empty
  for i in [0:8] do
    a := a.push (UInt8.ofNat (((n >>> (UInt64.ofNat (8 * (7 - i)))) &&& 0xff).toNat))
  pure a

def rdU64 (b : ByteArray) (off : Nat) : UInt64 := Id.run do
  let mut v : UInt64 := 0
  for i in [0:8] do
    v := (v <<< 8) ||| (b[off + i]!).toUInt64
  pure v

/-- FNV-1a 64 over the bytes — a deterministic digest for equality (not cryptographic). -/
def fnv (b : ByteArray) : UInt64 := Id.run do
  let mut h : UInt64 := 1469598103934665603
  for i in [0:b.size] do
    h := (h ^^^ (b[i]!).toUInt64) * 1099511628211
  pure h

/-! ## deterministic fixed-point sim (scale 1<<16) -/

abbrev Body := Int × Int           -- (pos, vel), fixed-point
def N : Nat := 8
def SCALE : Int := 65536
def DT : Int := 1024               -- 1/64 * SCALE
def G : Int := -10 * SCALE / 64    -- gravity per tick, fixed-point
def FLOOR : Int := 0

def initBodies : Array Body := Id.run do
  let mut a := #[]
  for i in [0:N] do
    a := a.push (((Int.ofNat i) * SCALE * 2 + 3 * SCALE), (0 : Int))
  pure a

/-- One deterministic tick: gravity, floor bounce, and a fixed-order neighbour velocity swap. -/
def stepBodies (bs : Array Body) : Array Body := Id.run do
  let mut a := bs
  for i in [0:a.size] do
    let (p, v) := a[i]!
    let v := v + G
    let p := p + v * DT / SCALE
    let (p, v) := if p < FLOOR then (FLOOR, (-v) / 2) else (p, v)
    a := a.set! i (p, v)
  for i in [0:a.size - 1] do
    let (pi, vi) := a[i]!
    let (pj, vj) := a[i + 1]!
    if Int.natAbs (pj - pi) < Int.natAbs SCALE then
      a := a.set! i (pi, vj)
      a := a.set! (i + 1) (pj, vi)
  pure a

def serBodies (bs : Array Body) : ByteArray := Id.run do
  let mut b := ByteArray.empty
  for (p, v) in bs do
    b := b ++ u64be (UInt64.ofNat ((p + (1 <<< 40)).toNat))
    b := b ++ u64be (UInt64.ofNat ((v + (1 <<< 40)).toNat))
  pure b

def deserBodies (b : ByteArray) : Array Body := Id.run do
  let mut a := #[]
  let mut off := 0
  for _ in [0:N] do
    let p := (Int.ofNat (rdU64 b off).toNat) - (1 <<< 40)
    let v := (Int.ofNat (rdU64 b (off + 8)).toNat) - (1 <<< 40)
    a := a.push (p, v); off := off + 16
  pure a

def digestBodies (bs : Array Body) : UInt64 := fnv (serBodies bs)

/-! ## the epoch-fenced lease over FDB -/

def lkey (i : Nat) : ByteArray := s!"L/{i}".toUTF8
def hkey (i : Nat) : ByteArray := s!"H/{i}".toUTF8
def skey (i : Nat) : ByteArray := s!"S/{i}".toUTF8

structure Lease where
  owner : UInt8
  epoch : UInt64

def encLease (l : Lease) : ByteArray := (ByteArray.empty.push l.owner) ++ u64be l.epoch
def decLease (b : ByteArray) : Lease := { owner := b[0]!, epoch := rdU64 b 1 }

def encHb (owner : UInt8) (epoch seq : UInt64) : ByteArray :=
  (ByteArray.empty.push owner) ++ u64be epoch ++ u64be seq

def encState (tick : UInt64) (blob : ByteArray) : ByteArray := u64be tick ++ blob
def stTick (b : ByteArray) : UInt64 := rdU64 b 0
def stBlob (b : ByteArray) : ByteArray := b.extract 8 b.size

/-- Run a read-modify-write and commit, retrying only on 1020 conflict. -/
partial def transactV (db : Db) (body : Txn → IO α) : IO α := do
  let rec go : Nat → IO α
    | 0 => throw (IO.userError "transactV: out of retries")
    | fuel + 1 => do
      let t ← db.begin
      let a ← body t
      let r ← t.commit
      match r with
      | .ok => t.destroy; pure a
      | .commitUnknown => t.destroy; pure a
      | .conflict => t.destroy; go fuel
  go 50

def initState (db : Db) (i : Nat) (tick : UInt64) (blob : ByteArray) : IO Unit :=
  transactV db (fun t => do
    t.set (skey i) (encState tick blob)
    t.clear (lkey i); t.clear (hkey i))

/-- Standby takeover: bump the epoch (the fence) and load durable state — one txn. -/
def claimFenced (db : Db) (i : Nat) (me : UInt8) : IO (UInt64 × UInt64 × ByteArray) :=
  transactV db (fun t => do
    let cur ← t.get (lkey i)
    let newEpoch := match cur with | some b => (decLease b).epoch + 1 | none => 1
    t.set (lkey i) (encLease { owner := me, epoch := newEpoch })
    t.set (hkey i) (encHb me newEpoch 0)
    let s ← t.get (skey i)
    let (tick, blob) := match s with | some b => (stTick b, stBlob b) | none => ((0 : UInt64), ByteArray.empty)
    pure (newEpoch, tick, blob))

/-- The fenced per-tick commit: rejected (nothing written) unless we still hold the epoch. -/
def commitFenced (db : Db) (i : Nat) (me : UInt8) (myEpoch prevTick : UInt64) (blob : ByteArray) :
    IO (Bool × String) :=
  transactV db (fun t => do
    let cur ← t.get (lkey i)
    match cur with
    | none => pure (false, "fenced:no-lease")
    | some lb =>
      let l := decLease lb
      if l.owner != me || l.epoch != myEpoch then
        pure (false, "fenced:stale-epoch")
      else do
        let s ← t.get (skey i)
        let curTick := match s with | some b => stTick b | none => (0 : UInt64)
        if curTick != prevTick then
          pure (false, "stale-tick")
        else do
          t.set (skey i) (encState (prevTick + 1) blob)
          t.set (hkey i) (encHb me myEpoch (prevTick + 1))
          pure (true, ""))

def readLease (db : Db) (i : Nat) : IO (Option Lease) :=
  transactV db (fun t => do pure ((← t.get (lkey i)).map decLease))

/-! ## experiments -/

/-- Step an island from its durable tick to `target`, committing each tick under `epoch`; stops
    early (returns the tick reached) if fenced — i.e. superseded. -/
partial def stepTo (db : Db) (i : Nat) (me : UInt8) (epoch target : UInt64) : IO UInt64 := do
  let s ← transactV db (fun t => t.get (skey i))
  let (tick0, blob) := match s with | some b => (stTick b, stBlob b) | none => ((0 : UInt64), ByteArray.empty)
  let bs0 := if blob.size == N * 16 then deserBodies blob else initBodies
  let rec go (tick : UInt64) (bs : Array Body) : IO UInt64 := do
    if tick >= target then pure tick
    else do
      let bs := stepBodies bs
      let (ok, _) ← commitFenced db i me epoch tick (serBodies bs)
      if ok then go (tick + 1) bs else pure tick
  go tick0 bs0

def runBaseline (db : Db) (i : Nat) (target : UInt64) : IO UInt64 := do
  initState db i 0 (serBodies initBodies)
  let _ ← claimFenced db i (UInt8.ofNat 'O'.toNat)
  let _ ← stepTo db i (UInt8.ofNat 'O'.toNat) 1 target
  let s ← transactV db (fun t => t.get (skey i))
  pure (digestBodies (deserBodies (stBlob (s.getD ByteArray.empty))))

/-- 0: concurrent stale-vs-current commit on the same tick; exactly one writes, R rounds. -/
def testNoWindow (db : Db) (rounds : Nat) : IO Bool := do
  let i := 700
  initState db i 0 (serBodies initBodies)
  let X := UInt8.ofNat 'X'.toNat
  let _ ← claimFenced db i X
  let mut doubleWrites := 0
  let mut staleRejected := 0
  for _ in [0:rounds] do
    let some l ← readLease db i | throw (IO.userError "no lease")
    let e := l.epoch
    let s ← transactV db (fun t => t.get (skey i))
    let tick := stTick (s.getD ByteArray.empty)
    let blob := stBlob (s.getD ByteArray.empty)
    let curT ← IO.asTask (commitFenced db i X e tick blob) .dedicated
    let staleT ← IO.asTask (commitFenced db i X (e - 1) tick blob) .dedicated
    let curR ← IO.ofExcept (← IO.wait curT)
    let staleR ← IO.ofExcept (← IO.wait staleT)
    if staleR.1 then doubleWrites := doubleWrites + 1 else staleRejected := staleRejected + 1
    let some l2 ← readLease db i | throw (IO.userError "no lease2")
    if l2.epoch != e then doubleWrites := doubleWrites + 1
    let mut landed := curR.1
    for _ in [0:10] do
      if landed then pure () else
        let (ok, _) ← commitFenced db i X e tick blob
        landed := ok
    let s2 ← transactV db (fun t => t.get (skey i))
    if stTick (s2.getD ByteArray.empty) != tick + 1 then doubleWrites := doubleWrites + 1
  let v := if doubleWrites == 0 && staleRejected == rounds then "PASS" else "FAIL"
  IO.println s!"[0 fence-no-window] rounds={rounds} stale-rejected={staleRejected} DOUBLE-WRITES={doubleWrites}"
  IO.println s!"  VERDICT: {v} (exactly one writer per tick; no window)"
  pure (v == "PASS")

/-- 1 + 2: owner dies at K; survivor claims (epoch bump) and resumes bit-identically; the
    returning owner (stale epoch) cannot write and steps down. -/
def testResumeAndFence (db : Db) (target killAt : UInt64) : IO Bool := do
  let i := 701
  let baseDigest ← runBaseline db i target
  initState db i 0 (serBodies initBodies)
  let O := UInt8.ofNat 'O'.toNat
  let Sb := UInt8.ofNat 'S'.toNat
  let (oEpoch, _, _) ← claimFenced db i O
  let reached ← stepTo db i O oEpoch killAt
  let (sEpoch, resumedFrom, _) ← claimFenced db i Sb
  let _ ← stepTo db i Sb sEpoch target
  let sState ← transactV db (fun t => t.get (skey i))
  let failDigest := digestBodies (deserBodies (stBlob (sState.getD ByteArray.empty)))
  let (retOk, retReason) ← commitFenced db i O oEpoch reached (serBodies initBodies)
  let bitIdentical := failDigest == baseDigest
  let v1 := if bitIdentical then "PASS" else "FAIL"
  let v2 := if retOk == false then "PASS" else "FAIL"
  IO.println s!"[1 deterministic resume]"
  IO.println s!"  baseline digest={baseDigest}  owner died at {reached}, survivor claimed epoch {sEpoch} from tick {resumedFrom}, resumed to {target}"
  IO.println s!"  resumed digest={failDigest}  bit-identical={bitIdentical}"
  IO.println s!"  VERDICT: {v1}"
  IO.println s!"[2 stale / returning owner]"
  IO.println s!"  returning owner (epoch {oEpoch}) commit: wrote={retOk} reason={retReason} (current epoch {sEpoch})"
  IO.println s!"  VERDICT: {v2} (superseded owner cannot write; steps down)"
  pure (bitIdentical && retOk == false)

end Spike5027

open Spike5027 in
def main (args : List String) : IO Unit := do
  let clusterFile ← match args with
    | path :: _ => pure path
    | [] => throw (IO.userError "usage: warmstandby <cluster-file>")
  initClient
  let db ← Db.open clusterFile
  let r0 ← testNoWindow db 200
  let r12 ← testResumeAndFence db 300 120
  db.close
  IO.println s!"\nSUMMARY: no_window={r0} resume+fence={r12}"
  if r0 && r12 then pure () else throw (IO.userError "a verdict FAILED")
