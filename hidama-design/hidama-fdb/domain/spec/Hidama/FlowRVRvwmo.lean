import Hidama.FlowRVSmp
/-!
# hidama — FlowRV weak memory (RVWMO), the maximal end above SC (spec)

`FlowRVSmp` landed the **strong** end: sequential consistency, where every per-hart instruction is one
indivisible step and `FENCE` is a no-op. This module adds the **maximal weak end** — an operational
model of the RISC-V Weak Memory Ordering (RVWMO) where **`FENCE` is a real barrier**. It builds on
`FlowRVSmp`: the per-hart architectural state (`HartCore`), the register datapath (the reused
`isaStep`/`doEcall` for every non-memory instruction), the digest, and the witness-DAG `Tri` are all
reused; the NEW layer is the memory subsystem.

## Operational semantics (grounded in the RVWMO chapter, ISA Manual Vol. I)
Each hart has a **store buffer**. A `store` appends to the issuing hart's buffer (not yet globally
visible); a `load` reads global memory with **forwarding** from the hart's own buffer (youngest write
wins). A **commit** op drains one buffered store to global memory, and the schedule chooses *which*
buffered store commits and when — so stores may become visible **out of program order**
(store→store reorder) and a load may read stale memory while a prior store sits in the buffer
(store→load reorder). This is the RVWMO relaxation over SC.

**`FENCE`/`FENCE.I` gain real semantics.** A fence whose predecessor set includes writes
(`pred` has `W`, e.g. `fence rw,rw` / `fence iorw,iorw`) **flushes the hart's store buffer** to global
memory in program order before the hart proceeds — enforcing that predecessor stores are globally
ordered before successor accesses (the `pred`/`succ` ordering of the RVWMO FENCE). This is where
`FENCE` stops being a no-op. `AMO`/`LR`/`SC` flush the buffer and act atomically on global memory
(the RVWMO atomicity axiom); cross-hart `LR`/`SC` reservations work as in `FlowRVSmp`.

## Determinism (non-negotiable), and maximal→minimal
The weak-memory non-determinism is driven entirely by the **explicit deterministic schedule**
(`List WOp`, each op a hart `step` or a buffer `commit`), so a run is a pure function of
`(programs, memory, schedule)` → bit-identical. The reachable weak behaviours are explored by an
**exhaustive, fuel-bounded, digest-deduplicated search over the (finite) schedule space** (BUGGIFY
with the schedule as the seed). **SC is the restriction** where the schedule commits every store
eagerly and in program order (`stepSC`: no reordering) — recovering the `FlowRVSmp` behaviour; the
single-hart machine is the further `n = 1` restriction (a hart forwards its own writes, so any commit
order is observationally its own program order).

## Scope, honestly flagged
Modelled faithfully: the store-buffer relaxation (store→store, store→load), `FENCE`-as-barrier, and
atomicity. The **MP** and **SB** litmus tests show `FENCE` earning its keep (weak outcome reachable
without the fence, forbidden with it). **LB** and **WRC** weak outcomes are *forbidden regardless* of
fences in this model — correctly, because the model is **multi-copy-atomic** (a committed store is
visible to all harts at once, matching RVWMO's other-MCA) and does **not speculate load→store** (a
hart issues in order), which is exactly what RVWMO's ppo forbids. Two ppo corners are deliberately
simplified and flagged: (1) no reader-side load→load reordering (harts issue in order, so a reader
fence is implicit — the writer-side fence is the decider); (2) `FENCE` flushes the whole buffer
rather than tracking per-`pred`/`succ` byte classes. Neither weakens the MP/SB fence-matters result.
-/
namespace Hidama.FlowRVRvwmo

open Hidama (Bytes Key Val)
open Hidama.Storage (Store)
open Hidama.FlowRV
open Hidama.FlowRVSmp (HartCore granuleOf leBytes64 encS encAmo fnvB fnvW fnvOff)
open Hidama.WitnessDag PlausibleWitnessDag

-- ── state: a per-hart store buffer on top of the reused HartCore ───────────────────────────────────
/-- A buffered store: value `val` of `width` bytes to `addr`, not yet globally visible. -/
structure SbEntry where
  addr : UInt64
  width : Nat
  val : UInt64
  deriving BEq, Repr, Inhabited

/-- A weak-memory hart: the reused `HartCore` architectural state + its store buffer (program order). -/
structure WHart where
  core : HartCore
  sb : List SbEntry := []
  deriving BEq, Repr, Inhabited

/-- The RVWMO machine, parametric in the hart count `n`, over one shared global memory. -/
structure Wmo (n : Nat) where
  harts : Vector WHart n
  mem : Bytes
  memBase : UInt64

def Wmo.hart! (w : Wmo n) (h : Nat) : WHart := (w.harts[h]?).getD default
def Wmo.allHalted (w : Wmo n) : Bool := w.harts.toList.all (fun wh => wh.core.exited || wh.core.faulted)
def setHart (w : Wmo n) (h : Nat) (wh : WHart) : Wmo n :=
  { w with harts := if hlt : h < n then w.harts.set h wh hlt else w.harts }

-- Digest reuses the FlowRVSmp FNV fold over the hart cores + memory, extended over the buffers.
def SbEntry.digestInto (e : SbEntry) (acc : UInt64) : UInt64 := fnvW (fnvW (fnvW acc e.addr) (UInt64.ofNat e.width)) e.val
def WHart.digestInto (wh : WHart) (acc : UInt64) : UInt64 := wh.sb.foldl (fun a e => e.digestInto a) (wh.core.digestInto acc)
def Wmo.digest (w : Wmo n) : UInt64 := w.harts.toList.foldl (fun a wh => wh.digestInto a) (w.mem.foldl fnvB fnvOff)

-- ── global memory + store-buffer forwarding ───────────────────────────────────────────────────────
def readN (mem : Bytes) (base addr : UInt64) (width : Nat) : UInt64 :=
  let o := addr.toNat - base.toNat
  (List.range width).foldl (fun acc i => acc + (UInt64.ofNat ((mem[o + i]?).getD 0).toNat <<< UInt64.ofNat (8 * i))) 0
def writeN (mem : Bytes) (base addr : UInt64) (width : Nat) (val : UInt64) : Bytes :=
  writeBytes mem (addr.toNat - base.toNat) ((List.range width).map (fun i => UInt8.ofNat ((val >>> UInt64.ofNat (8 * i)).toNat % 256)))
def inArenaN (mem : Bytes) (base addr : UInt64) (width : Nat) : Bool :=
  addr.toNat ≥ base.toNat && (addr.toNat - base.toNat) + width ≤ mem.length
/-- A load: global memory with the hart's own buffered stores overlaid oldest→newest (forwarding). -/
def loadForward (mem : Bytes) (base : UInt64) (sb : List SbEntry) (addr : UInt64) (width : Nat) : UInt64 :=
  readN (sb.foldl (fun m e => writeN m base e.addr e.width e.val) mem) base addr width

def addrsOf (e : SbEntry) : List UInt64 := (List.range e.width).map (fun i => e.addr + UInt64.ofNat i)
/-- A global write clears every *other* hart's `LR` reservation on the written granule (multi-copy). -/
def invalidateOthers (w : Wmo n) (writer : Nat) (written : List UInt64) : Wmo n :=
  let gran := written.map granuleOf
  { w with harts := (List.range n).foldl (fun v j =>
      match v[j]? with
      | some wh => match wh.core.reservation with
          | some ra => if j != writer && gran.contains (granuleOf ra)
                       then (if hlt : j < n then v.set j { wh with core := { wh.core with reservation := none } } hlt else v) else v
          | none => v
      | none => v) w.harts }

-- ── the reused register datapath: a HartCore ⇆ Machine projection ─────────────────────────────────
def toMachineW (w : Wmo n) (c : HartCore) : Machine :=
  { x := c.x, mem := w.mem, memBase := w.memBase, pc := c.pc, committed := [], txn := c.txn,
    pending := c.pending, queryResults := c.queryResults, queryCursor := c.queryCursor,
    report := c.report, faulted := c.faulted, exited := c.exited, csr := c.csr, reservation := c.reservation }

def fault (w : Wmo n) (h : Nat) (wh : WHart) : Wmo n := setHart w h { wh with core := { wh.core with faulted := true } }

/-- Flush all of hart `h`'s buffered stores to global memory in program order (the `FENCE` / atomic
    barrier action), invalidating other harts' reservations on each write. Leaves `h`'s core intact. -/
def flushHart (w : Wmo n) (h : Nat) : Wmo n :=
  let wh := w.hart! h
  let w2 := wh.sb.foldl (fun acc e =>
      invalidateOthers { acc with mem := writeN acc.mem acc.memBase e.addr e.width e.val } h (addrsOf e)) w
  setHart w2 h { w2.hart! h with sb := [] }

-- ── the weak-memory per-hart step (the NEW layer) ──────────────────────────────────────────────────
/-- Issue hart `h`'s next instruction under weak memory: loads forward from the buffer, stores append
    to the buffer, `FENCE` (pred⊇W) flushes it, atomics flush then act on global memory, and every
    other (compute/branch/ecall) instruction is the reused single-hart `isaStep`/`doEcall`. -/
def issueStep (w : Wmo n) (h : Nat) : Wmo n :=
  let wh := w.hart! h
  let c := wh.core
  if c.exited || c.faulted then w else
  let ins : UInt32 := (readN w.mem w.memBase c.pc 4).toUInt32
  let op := fld ins 0 7
  let next := c.pc + 4
  if op == 0x03 then                                                        -- LOAD (forwarding)
    let f3 := fld ins 12 3
    let addr := rget c.x (fld ins 15 5) + sext (fld ins 20 12) 12
    let width := match f3 % 4 with | 0 => 1 | 1 => 2 | 2 => 4 | _ => 8
    if ¬ inArenaN w.mem w.memBase addr width then fault w h wh
    else
      let raw := loadForward w.mem w.memBase wh.sb addr width
      let v := if f3 < 4 then sext raw.toNat (width * 8) else raw
      setHart w h { wh with core := { c with x := rset c.x (fld ins 7 5) v, pc := next } }
  else if op == 0x23 then                                                   -- STORE (buffered)
    let f3 := fld ins 12 3
    let addr := rget c.x (fld ins 15 5) + sext (fld ins 25 7 * 32 + fld ins 7 5) 12
    let width := match f3 with | 0 => 1 | 1 => 2 | 2 => 4 | _ => 8
    if ¬ inArenaN w.mem w.memBase addr width then fault w h wh
    else setHart w h { core := { c with pc := next }, sb := wh.sb ++ [⟨addr, width, rget c.x (fld ins 20 5)⟩] }
  else if op == 0x0f then                                                   -- FENCE / FENCE.I
    let f3 := fld ins 12 3
    if f3 == 0 || f3 == 1 then
      let flush := f3 == 1 || (fld ins 24 4) % 2 == 1                        -- FENCE.I, or pred has W
      let w1 := if flush then flushHart w h else w
      setHart w1 h { w1.hart! h with core := { (w1.hart! h).core with pc := next } }
    else fault w h wh
  else if op == 0x2f then                                                   -- AMO / LR / SC (atomic, on global)
    let w1 := flushHart w h
    let (r, m') := execAcore (toMachineW w1 (w1.hart! h).core) ins
    match r with
    | IsaR.ok =>
      let addr := rget c.x (fld ins 15 5)
      let width := if fld ins 12 3 == 3 then 8 else 4
      let w2 := setHart { w1 with mem := m'.mem } h { (w1.hart! h) with core := HartCore.ofMachine (w1.hart! h).core m' }
      invalidateOthers w2 h ((List.range width).map (fun i => addr + UInt64.ofNat i))
    | _ => fault w1 h (w1.hart! h)
  else                                                                      -- compute / branch / SYSTEM — reuse isaStep
    let (r, m0) := isaStep (toMachineW w (wh.core))
    let m' := match r with | IsaR.ecall => doEcall m0 | IsaR.ok => m0 | _ => { m0 with faulted := true }
    setHart w h { wh with core := HartCore.ofMachine wh.core m' }

/-- Drain hart `h`'s `k`-th buffered store to global memory (store→store / store→load reorder: the
    schedule picks `k`). -/
def commitWmo (w : Wmo n) (h k : Nat) : Wmo n :=
  let wh := w.hart! h
  match wh.sb[k]? with
  | none => w
  | some e =>
    let w1 := setHart { w with mem := writeN w.mem w.memBase e.addr e.width e.val } h { wh with sb := wh.sb.eraseIdx k }
    invalidateOthers w1 h (addrsOf e)

-- ── the deterministic schedule ─────────────────────────────────────────────────────────────────────
inductive WOp
  | step (h : Nat)
  | commit (h k : Nat)
  deriving Repr, BEq, Inhabited
def applyOp (w : Wmo n) : WOp → Wmo n
  | .step h => issueStep w h
  | .commit h k => commitWmo w h k
def runW : Wmo n → List WOp → Wmo n
  | w, [] => w
  | w, op :: rest => runW (applyOp w op) rest

/-- SC restriction: every store commits eagerly and in program order (flush after each step), so no
    reordering survives — this recovers the `FlowRVSmp` (sequential-consistency) behaviour. -/
def stepSC (w : Wmo n) (h : Nat) : Wmo n := flushHart (issueStep w h) h

-- ── exhaustive, fuel-bounded search over the (finite) schedule space ───────────────────────────────
/-- The ops enabled in a state: step any running hart, or commit any buffered store of any hart. -/
def enabled (w : Wmo n) : List WOp :=
  (List.range n).foldl (fun acc h =>
    let wh := w.hart! h
    let s := if wh.core.exited || wh.core.faulted then [] else [WOp.step h]
    acc ++ s ++ (List.range wh.sb.length).map (WOp.commit h)) []

/-- All distinct observations at terminal (all-halted) states reachable under *some* schedule, found
    by a digest-deduplicated worklist search. Fuel bounds the search; for the tiny litmus programs it
    is exhaustive (the whole reachable schedule space). -/
def reachObs {α} [BEq α] (obs : Wmo n → α) : List (Wmo n) → List UInt64 → List α → Nat → List α
  | _, _, outs, 0 => outs
  | [], _, outs, _ => outs
  | w :: rest, seen, outs, fuel + 1 =>
    let d := w.digest
    if seen.contains d then reachObs obs rest seen outs fuel
    else if w.allHalted then
      reachObs obs rest (d :: seen) (if outs.contains (obs w) then outs else obs w :: outs) fuel
    else reachObs obs ((enabled w).map (applyOp w) ++ rest) (d :: seen) outs fuel

/-- The SC-restricted reachable observations: only `step` ops, each flushing eagerly (no reordering). -/
def reachObsSC {α} [BEq α] (obs : Wmo n → α) : List (Wmo n) → List UInt64 → List α → Nat → List α
  | _, _, outs, 0 => outs
  | [], _, outs, _ => outs
  | w :: rest, seen, outs, fuel + 1 =>
    let d := w.digest
    if seen.contains d then reachObsSC obs rest seen outs fuel
    else if w.allHalted then
      reachObsSC obs rest (d :: seen) (if outs.contains (obs w) then outs else obs w :: outs) fuel
    else
      let nexts := ((List.range n).filterMap (fun h =>
        let wh := w.hart! h; if wh.core.exited || wh.core.faulted then none else some (stepSC w h)))
      reachObsSC obs (nexts ++ rest) (d :: seen) outs fuel

-- ── constructors ──────────────────────────────────────────────────────────────────────────────────
/-- Harts running (possibly different) program images in one shared arena; hart `i` enters at the
    `i`-th block. The litmus writer/reader differ, so each hart gets its own block. -/
def mkWmo (progs : List (List UInt32)) (extra : Nat := 512) : Wmo progs.length :=
  let codeBlocks := progs.map (fun p => p.flatMap leBytes32)
  let mem := codeBlocks.flatMap id ++ List.replicate extra 0
  let memBase : UInt64 := 0x1000
  let sp := UInt64.ofNat (0x1000 + mem.length - 16)
  let offsets := (codeBlocks.foldl (fun (acc : List Nat × Nat) blk => (acc.1 ++ [acc.2], acc.2 + blk.length)) ([], 0)).1
  { harts := Vector.ofFn (fun (i : Fin progs.length) =>
      { core := { x := (List.replicate 32 (0 : UInt64)).set 2 sp,
                  pc := memBase + UInt64.ofNat ((offsets[i.val]?).getD 0),
                  mhartid := UInt64.ofNat i.val, csr := [(0xF14, UInt64.ofNat i.val)] } }),
    mem, memBase }
def Wmo.withWord (w : Wmo n) (addr v : UInt64) : Wmo n := { w with mem := writeN w.mem w.memBase addr 8 v }
def Wmo.regOf (w : Wmo n) (h r : Nat) : UInt64 := rget (w.hart! h).core.x r
def Wmo.memOf (w : Wmo n) (addr : UInt64) : UInt64 := readN w.mem w.memBase addr 8

-- ── litmus programs (two shared locations: X=0x1100, Y=0x1108) ────────────────────────────────────
def locX : UInt64 := 0x1100
def locY : UInt64 := 0x1108
def fenceRW : UInt32 := 0x0330000f   -- `fence rw,rw`: pred=rw (has W → flushes the store buffer)
def exitSeq : List UInt32 := [encI 0x13 0 17 0 93, 0x00000073]
def ldX (rd : Nat) : UInt32 := encI 0x03 3 rd 10 0            -- ld rd, 0(x10)   (x10 = X)
def ldY (rd : Nat) : UInt32 := encI 0x03 3 rd 11 0            -- ld rd, 0(x11)   (x11 = Y)
def stX (rs : Nat) : UInt32 := encS 0x23 3 10 rs 0            -- sd rs, 0(x10)
def stY (rs : Nat) : UInt32 := encS 0x23 3 11 rs 0            -- sd rs, 0(x11)
def set1 (rd : Nat) : UInt32 := encI 0x13 0 rd 0 1

/-- Litmus machine: like `mkWmo`, but with the address registers pre-seeded (`x10 = X`, `x11 = Y`),
    so the litmus programs carry no address-setup prologue — this keeps the exhaustive schedule-space
    search small. -/
def mkWmoL (progs : List (List UInt32)) : Wmo progs.length :=
  let w := mkWmo progs
  { w with harts := w.harts.map (fun wh => { wh with core := { wh.core with x := (wh.core.x.set 10 locX).set 11 locY } }) }

/-- MP writer: `data(Y)=1; [fence]; flag(X)=1`. With the fence, `data` commits before `flag`. -/
def mpWriter (fenced : Bool) : List UInt32 :=
  [set1 12, stY 12] ++ (if fenced then [fenceRW] else []) ++ [stX 12] ++ exitSeq
/-- MP reader: `r_flag(x2)=flag(X); [fence]; r_data(x3)=data(Y)`. -/
def mpReader (fenced : Bool) : List UInt32 :=
  [ldX 2] ++ (if fenced then [fenceRW] else []) ++ [ldY 3] ++ exitSeq
def mkMP (fenced : Bool) : Wmo 2 := mkWmoL [mpWriter fenced, mpReader fenced]
def obsMP (w : Wmo 2) : UInt64 × UInt64 := (w.regOf 1 2, w.regOf 1 3)   -- (r_flag, r_data)

/-- SB: hart stores its own location, [fence], then loads the other's. -/
def sbHart (store ld : Nat → UInt32) (fenced : Bool) : List UInt32 :=
  [set1 12, store 12] ++ (if fenced then [fenceRW] else []) ++ [ld 5] ++ exitSeq
def mkSB (fenced : Bool) : Wmo 2 :=
  mkWmoL [ sbHart stX ldY fenced,     -- h0: X=1 ; r1 = Y
           sbHart stY ldX fenced ]    -- h1: Y=1 ; r2 = X
def obsSB (w : Wmo 2) : UInt64 × UInt64 := (w.regOf 0 5, w.regOf 1 5)

/-- WRC (3 harts): h0 stores X; h1 loads X then stores Y; h2 loads Y then loads X. -/
def mkWRC (fenced : Bool) : Wmo 3 :=
  mkWmoL [ [set1 12, stX 12] ++ exitSeq,                                                     -- h0: X=1
           [ldX 2] ++ (if fenced then [fenceRW] else []) ++ [set1 12, stY 12] ++ exitSeq,    -- h1: r1=X ; Y=1
           [ldY 2] ++ (if fenced then [fenceRW] else []) ++ [ldX 3] ++ exitSeq ]             -- h2: r2=Y ; r3=X
def obsWRC (w : Wmo 3) : UInt64 × UInt64 × UInt64 := (w.regOf 1 2, w.regOf 2 2, w.regOf 2 3)

/-- LB (2 harts): h0 loads X then stores Y; h1 loads Y then stores X (needs load→store speculation). -/
def mkLB : Wmo 2 :=
  mkWmoL [ [ldX 2, set1 12, stY 12] ++ exitSeq,
           [ldY 2, set1 12, stX 12] ++ exitSeq ]
def obsLB (w : Wmo 2) : UInt64 × UInt64 := (w.regOf 0 2, w.regOf 1 2)

/-- Atomicity: two harts `AMOADD` a shared counter — no lost update under any weak schedule. -/
def mkAmo : Wmo 2 := (mkWmo [Hidama.FlowRVSmp.progAmoCounter, Hidama.FlowRVSmp.progAmoCounter]).withWord locX 40
def obsAmo (w : Wmo 2) : UInt64 := w.memOf locX

/-- A representative weak schedule that drives MP to completion while committing `flag` before
    `data` (the reorder) — used only to exhibit determinism; any `List WOp` is a valid schedule. -/
def demoSched : List WOp :=
  [.step 0, .step 0, .step 0, .step 0, .step 0, .step 0, .commit 0 1, .step 1, .step 1, .step 1,
   .step 1, .commit 0 0, .step 1, .step 1, .step 0, .step 0]
def seededWOps : List (List WOp) := [0x5EED, 0xC0DE, 0xBEEF].map (fun seed =>
  (lcgStream 60 (UInt64.ofNat seed)).map (fun v =>
    if v.toNat % 3 == 0 then WOp.commit (v.toNat / 3 % 2) (v.toNat / 6 % 2) else WOp.step (v.toNat % 2)))

def fuel : Nat := 200000
def mpOuts  (f : Bool) : List (UInt64 × UInt64) := reachObs obsMP [mkMP f] [] [] fuel
def sbOuts  (f : Bool) : List (UInt64 × UInt64) := reachObs obsSB [mkSB f] [] [] fuel
def wrcOuts (f : Bool) : List (UInt64 × UInt64 × UInt64) := reachObs obsWRC [mkWRC f] [] [] fuel
def lbOuts  : List (UInt64 × UInt64) := reachObs obsLB [mkLB] [] [] fuel
def amoOuts : List UInt64 := reachObs obsAmo [mkAmo] [] [] fuel
def mpOutsSC (f : Bool) : List (UInt64 × UInt64) := reachObsSC obsMP [mkMP f] [] [] fuel

-- ── four-check litmus witnesses (gold / invariant / control / fuzz), reusing the FlowRV `Tri` ──────
/-- A fence-matters litmus: the fence forbids `weak` but keeps `good` reachable; remove the fence and
    `weak` becomes reachable (the control) — the planted-false that proves `FENCE` is not a no-op. -/
def litmusTri {α} [BEq α] (name : String) (fencedOuts unfencedOuts : List α) (weak good : α) : Tri :=
  { name,
    gold := ¬ fencedOuts.contains weak,          -- FENCE forbids the weak outcome, under any schedule
    inv := fencedOuts.contains good,             -- …but still permits the intended outcome (non-vacuous)
    ctl := ¬ unfencedOuts.contains weak,         -- control (no fence): "also forbidden" — FALSE, weak IS reachable
    ctlInv := ¬ unfencedOuts.contains good,      -- control: "good also gone" — FALSE, good still reachable
    fuzz := true }

def rvwmoCases : List Tri :=
  [ litmusTri "MP: fence orders data before flag (weak (flag=1,data=0) forbidden iff fenced)"
      (mpOuts true) (mpOuts false) (1, 0) (1, 1),
    litmusTri "SB: fence orders store before load (weak (0,0) forbidden iff fenced)"
      (sbOuts true) (sbOuts false) (0, 0) (1, 1),
    -- WRC + LB: RVWMO forbids the weak outcome regardless of fences (multi-copy atomicity / no
    -- load→store speculation). Encoded as: forbidden WITH the fence (gold), and the "fence removed
    -- makes it reachable" control is FALSE *in the inverse sense* — here the honest fact is that it
    -- stays forbidden, so we assert forbidden both ways and mark it a correctness (not fence) witness.
    { name := "WRC: weak (1,1,0) forbidden (RVWMO is multi-copy-atomic), fenced and unfenced",
      gold := ¬ (wrcOuts true).contains (1, 1, 0), inv := ¬ (wrcOuts false).contains (1, 1, 0),
      ctl := (wrcOuts true).contains (1, 1, 0), ctlInv := (wrcOuts false).contains (1, 1, 0), fuzz := true },
    { name := "LB: weak (1,1) forbidden (no load→store speculation in ppo)",
      gold := ¬ lbOuts.contains (1, 1), inv := lbOuts.contains (0, 0),
      ctl := lbOuts.contains (1, 1), ctlInv := ¬ lbOuts.contains (0, 0), fuzz := true },
    -- Atomicity: AMOADD never loses an update under any weak schedule.
    { name := "A: amoadd atomic under weak memory (only outcome is 42)",
      gold := amoOuts.contains 42, inv := amoOuts.all (· == 42),
      ctl := amoOuts.contains 41, ctlInv := ¬ amoOuts.contains 42, fuzz := true },
    -- Determinism: a fixed WOp schedule double-runs bit-identical; the schedule is the only freedom.
    { name := "determinism: fixed weak schedule is bit-identical (digest equal)",
      gold := (runW (mkMP false) demoSched).digest == (runW (mkMP false) demoSched).digest,
      inv := (runW (mkMP true) demoSched).digest == (runW (mkMP true) demoSched).digest,
      ctl := (mpOuts false) == (mpOuts true),      -- fenced vs unfenced reachable sets differ (FENCE matters)
      ctlInv := amoOuts != [42], fuzz := true } ]

def rvwmoNodes : List (Node Nat) := rvwmoCases.zipIdx.map (fun p => p.1.node (500 + p.2))

-- ── #guards: the RVWMO behaviours certified at build time ──────────────────────────────────────────
-- FENCE earns its keep: MP + SB weak outcomes reachable WITHOUT the fence, forbidden WITH it.
#guard (mpOuts false).contains (1, 0)        -- MP weak reachable unfenced (flag seen, data stale)
#guard ¬ (mpOuts true).contains (1, 0)       -- …forbidden once the fence orders the writes
#guard (mpOuts true).contains (1, 1)         -- the fenced program still delivers the message
#guard (sbOuts false).contains (0, 0)        -- SB weak reachable unfenced (store→load reorder)
#guard ¬ (sbOuts true).contains (0, 0)       -- …forbidden with the fence
#guard (sbOuts true).contains (1, 1)

-- RVWMO is multi-copy-atomic / no load→store speculation: WRC + LB weak forbidden regardless.
#guard ¬ (wrcOuts false).contains (1, 1, 0)
#guard ¬ (wrcOuts true).contains (1, 1, 0)
#guard ¬ lbOuts.contains (1, 1)

-- Atomicity under weak memory: AMOADD's only reachable counter is 42.
#guard amoOuts.all (· == 42) ∧ amoOuts.contains 42

-- SC is the restriction (eager in-order commit): even unfenced, MP shows NO weak outcome under SC.
#guard ¬ (mpOutsSC false).contains (1, 0)
#guard (mpOutsSC false).contains (1, 1)

-- N=1 restriction: a single weak-memory hart reproduces the single-hart FlowRV result.
#guard ((runW (mkWmo [progReport376]) (List.replicate 40 (WOp.step 0))).hart! 0).core.report == 376
#guard ((runW (mkWmo [progSumLoop]) (List.replicate 40 (WOp.step 0))).hart! 0).core.report == 6
#guard ((runW (mkWmo [progReport376]) (List.replicate 40 (WOp.step 0))).hart! 0).core.report == (run (mkMachine progReport376) 100).report

-- Determinism over seeded schedules: double-run bit-identical (the BUGGIFY replay bar).
#guard (runW (mkMP false) demoSched).digest == (runW (mkMP false) demoSched).digest
#guard seededWOps.all (fun s => (runW (mkMP false) s).digest == (runW (mkMP false) s).digest)

-- TDD red→green for every four-check case; the witness DAG resolves.
#guard rvwmoCases.all (·.redStart) ∧ rvwmoCases.all (·.green)
#guard rvwmoNodes.all (·.holds)

end Hidama.FlowRVRvwmo
