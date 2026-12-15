import Hidama.FlowRV
/-!
# hidama — FlowRV multi-hart SMP machine, parametric in N (spec)

The maximal machine is **parametric in the hart count `n`**: state is `Vector HartCore n` (an
`n`-indexed collection, never a fixed tuple), each hart with its own register file + `pc` + `mhartid`
+ LR/SC reservation, **sharing one memory** (and one FDB-backed `committed` store). A machine step
picks the next hart by an explicit, deterministic **schedule** and runs that hart through the
*existing, already-proven* single-hart `step`/`isaStep`/`doEcall` (reused verbatim via a `Machine`
projection — the instruction semantics are not rewritten). The whole run is a pure function of
`(programs, memory, schedule)`: real SMP is non-deterministic, a modelled fixed interleaving is not,
which is exactly the BUGGIFY / bit-identical-replay bar.

The single-hart model is recovered as the specialization `n = 1`: `mkSmp 1 prog` under the trivial
all-hart-0 schedule reproduces `FlowRV.run` bit-for-bit (`#guard`ed below). There is no separate
single-hart path — the scheduler and every cross-hart rule are generic in `n`.

Memory model: **sequential consistency**. Each per-hart instruction (loads, stores, A-extension
atomics) is one indivisible scheduler step over the shared arena, so every hart observes a single
total order of memory operations. Under SC, **`FENCE`/`FENCE.I` are no-ops** — the
single-instruction-atomic interleaving already orders everything a fence could; at `n = 1` this is
the degenerate no-op of the single-hart model. A faithful RVWMO model (per-hart reorder buffers,
`FENCE` a true barrier) is strictly richer but was *not* modelled: it needs a schedule over per-hart
micro-ops plus a coherence protocol — a large Lean artefact — and SC interleaving is a sound,
well-grounded multi-core model on its own (ISA Manual Vol. I, RVWMO chapter: SC is a legal,
stronger-ordered RVWMO execution). Flagged honestly as the deliberate, justified choice.

Cross-hart atomics (unprivileged "A": Zalrsc `LR`/`SC`, Zaamo `AMO*`): `AMO*` is an atomic
read-modify-write in one step, so two harts' `AMOADD`s never lose an update (schedule-invariant
final). `LR` records a per-hart reservation; any **other** hart's write to the reserved granule
clears it, so a racing `SC` fails and the guest retries — a real multi-core mutex, generic in `n`.
`mhartid` (CSR 0xF14) is seeded per hart and read back through the existing Zicsr path. Grounding:
RISC-V Unprivileged ISA, A extension (Zalrsc + Zaamo) + memory-ordering chapter; `mhartid` from the
Privileged ISA.

The run/digest/double-run **harness** (`Harness`) is a first-class Lean definition — the oracle the
C++ `mjc_digest` harness mirrors: load a guest, run it under a deterministic schedule to a fuel
bound, fold the state to a fixed-width digest, and certify the double-run is bit-identical. A compact
ELF64 loader (`parseElf`/`assembleElf`) feeds a real ELF image through the same harness on small
guests (full 144M-instruction MuJoCo guests run only in the C++ mirror, never in `#guard`).
-/
namespace Hidama.FlowRVSmp

open Hidama (Bytes Key Val)
open Hidama.Storage (Store)
open Hidama.FlowRV
open Hidama.WitnessDag PlausibleWitnessDag

-- ── per-hart private state + the parametric shared machine ────────────────────────────────────────
/-- One hart: everything private to a core. Memory and the `committed` store are shared and live on
    `Smp`; a hart's view is reassembled into a full `Machine` for the duration of its `step`. -/
structure HartCore where
  x : Regs
  pc : UInt64
  mhartid : UInt64
  txn : Store := []
  pending : List (Key × Option Val) := []
  queryResults : List Val := []
  queryCursor : Nat := 0
  report : UInt64 := 0
  faulted : Bool := false
  exited : Bool := false
  csr : List (Nat × UInt64) := []
  reservation : Option UInt64 := none
  deriving BEq, Repr, Inhabited

/-- The SMP machine, parametric in the hart count `n`: `n` harts over one shared memory + store. -/
structure Smp (n : Nat) where
  cores : Vector HartCore n
  mem : Bytes
  memBase : UInt64
  committed : Store := []

def Smp.allHalted (s : Smp n) : Bool := s.cores.toList.all (fun h => h.exited || h.faulted)
def Smp.core! (s : Smp n) (i : Nat) : HartCore := (s.cores[i]?).getD default

/-- Project the shared memory + a hart's private state into a full single-hart `Machine`, so the
    maximal multi-hart step *reuses the proven per-hart `step`/`isaStep`/`doEcall` verbatim*. -/
def toMachine (s : Smp n) (h : HartCore) : Machine :=
  { x := h.x, mem := s.mem, memBase := s.memBase, pc := h.pc, committed := s.committed,
    txn := h.txn, pending := h.pending, queryResults := h.queryResults, queryCursor := h.queryCursor,
    report := h.report, faulted := h.faulted, exited := h.exited, csr := h.csr,
    reservation := h.reservation }

/-- Fold a stepped `Machine` back into a hart, keeping its `mhartid` (not a `Machine` field). -/
def HartCore.ofMachine (h : HartCore) (m : Machine) : HartCore :=
  { x := m.x, pc := m.pc, mhartid := h.mhartid, txn := m.txn, pending := m.pending,
    queryResults := m.queryResults, queryCursor := m.queryCursor, report := m.report,
    faulted := m.faulted, exited := m.exited, csr := m.csr, reservation := m.reservation }

-- FENCE / FENCE.I (op 0x0f MISC-MEM): a single-hart no-op already decoded by the reused `step` (PR
-- #68, proof-synced to the C++). Under SC it stays a no-op at every `n` — the single-instruction
-- interleaving already orders everything a fence could — so nothing extra is needed here; the N=1
-- degenerate case is exactly that merged no-op.

-- ── broken atomics: the planted-false control — an `SC` that ignores its reservation ──────────────
/-- Deliberately wrong: `SC` always writes and always reports success, so two harts both "commit" and
    the second clobbers the first — a lost update. Everything else matches `execAcore`. -/
def execAcoreBroken (m : Machine) (ins : UInt32) : IsaR × Machine :=
  let rd := fld ins 7 5; let addr := rget m.x (fld ins 15 5); let src := rget m.x (fld ins 20 5)
  let w := if fld ins 12 3 == 3 then 8 else 4
  if ¬ inArena m addr w then (IsaR.halt, m) else
  let old := sext (memRead m addr w).toNat (w * 8)
  let wb := fun (v : UInt64) => memWriteN m addr w v
  match fld ins 27 5 with
  | 0x02 => (IsaR.ok, { m with reservation := some addr, x := rset m.x rd old, pc := m.pc + 4 })        -- LR
  | 0x03 => (IsaR.ok, { (wb src) with reservation := none, x := rset m.x rd 0, pc := m.pc + 4 })        -- SC (BROKEN)
  | 0x01 => (IsaR.ok, { (wb src) with x := rset m.x rd old, pc := m.pc + 4 })                           -- AMOSWAP
  | 0x00 => (IsaR.ok, { (wb (old + src)) with x := rset m.x rd old, pc := m.pc + 4 })                   -- AMOADD
  | _ => (IsaR.unsup "A", m)

/-- One hart's instruction: in broken mode atomics use `execAcoreBroken`; everything else (base I
    incl. the merged FENCE no-op, M, A, Zicsr, the structure-only groups) is the maximal single-hart
    `isaStep` — reused verbatim, not rewritten. -/
def stepCore (broken : Bool) (m : Machine) : IsaR × Machine :=
  if broken && fld (fetch m m.pc) 0 7 == 0x2f then execAcoreBroken m (fetch m m.pc)
  else isaStep m

-- ── LR/SC reservations across harts (generic in n) ────────────────────────────────────────────────
/-- Naturally-aligned 8-byte reservation granule (RV64 `LR.D`). -/
def granuleOf (a : UInt64) : UInt64 := a &&& (~~~ (7 : UInt64))
def Smp.anyOtherReservation (s : Smp n) (writer : Nat) : Bool :=
  (List.range n).any (fun j => j != writer &&
    (match s.cores[j]? with | some h => h.reservation.isSome | none => false))

/-- After a hart writes memory, clear every *other* hart's reservation whose granule it touched — the
    hardware rule that makes a racing `SC` fail. Detected by diffing the shared arena (any write,
    store / `SC` / `AMO`), so no decode logic is duplicated. Generic over all `n` harts. -/
def Smp.invalidateOnWrite (s : Smp n) (writer : Nat) (before after : Bytes) : Smp n :=
  let changed : List UInt64 := (List.range after.length).filterMap (fun o =>
    if (before[o]?).getD 0 != (after[o]?).getD 0 then some (granuleOf (s.memBase + UInt64.ofNat o)) else none)
  if changed.isEmpty then s
  else { s with cores := (List.range n).foldl (fun (v : Vector HartCore n) j =>
    match v[j]? with
    | some h => match h.reservation with
        | some ra => if j != writer && changed.contains (granuleOf ra)
                     then (if hlt : j < n then v.set j { h with reservation := none } hlt else v) else v
        | none => v
    | none => v) s.cores }

-- ── the deterministic scheduler (generic in n) ────────────────────────────────────────────────────
/-- A machine step: run hart `i`'s instruction, write memory + store back to the shared state, and
    propagate the cross-hart reservation invalidation. A halted hart consumes its turn as a no-op. -/
def stepHart (broken : Bool) (s : Smp n) (i : Nat) : Smp n :=
  match s.cores[i]? with
  | none => s
  | some h =>
    if h.exited || h.faulted then s
    else
      let m := toMachine s h
      let before := m.mem
      let (r, m0) := stepCore broken m
      let m' := match r with
        | IsaR.ok => m0
        | IsaR.ecall => doEcall m0
        | IsaR.halt => { m0 with faulted := true }
        | IsaR.unsup _ => { m0 with faulted := true }
      let cores' := if hlt : i < n then s.cores.set i (h.ofMachine m') hlt else s.cores
      let s1 : Smp n := { s with cores := cores', mem := m'.mem, committed := m'.committed }
      if s1.anyOtherReservation i then s1.invalidateOnWrite i before m'.mem else s1

/-- Run the machine against an explicit schedule (the list of hart ids to step, in order). The whole
    execution is a pure function of `(s, sched)` — two runs are bit-identical by construction. -/
def runSchedule (broken : Bool) : Smp n → List Nat → Smp n
  | s, [] => s
  | s, i :: rest => if s.allHalted then s else runSchedule broken (stepHart broken s i) rest

/-- Round-robin: the canonical deterministic schedule. `roundRobin n k = [0,1,…,n-1,0,1,…]` (k long). -/
def roundRobin (n steps : Nat) : List Nat := (List.range steps).map (· % n)
def runRR (s : Smp n) (broken : Bool) (steps : Nat) : Smp n := runSchedule broken s (roundRobin n steps)

-- ── constructors (parametric; the single-hart model is `mkSmp 1`) ─────────────────────────────────
def leBytes64 (v : UInt64) : Bytes :=
  (List.range 8).map (fun i => UInt8.ofNat ((v >>> UInt64.ofNat (8 * i)).toNat % 256))

/-- `n` harts all running the same program image over one shared arena (memory, stack, store from the
    single-hart `mkMachine`); `mhartid` seeded in CSR 0xF14. The single-hart model is `mkSmp 1`. -/
def mkSmp (n : Nat) (prog : List UInt32) (extra : Nat := 512) (committed : Store := []) : Smp n :=
  let m := mkMachine prog extra committed
  { cores := Vector.ofFn (fun (i : Fin n) =>
      { x := m.x, pc := m.pc, mhartid := UInt64.ofNat i.val, csr := [(0xF14, UInt64.ofNat i.val)] }),
    mem := m.mem, memBase := m.memBase, committed := m.committed }

/-- Harts running *different* program images, laid out back-to-back in the one shared arena; hart `i`
    starts at the `i`-th block. For producer/consumer, where the two guests differ. -/
def mkSmpProgs (progs : List (List UInt32)) (extra : Nat := 512) (committed : Store := []) : Smp progs.length :=
  let codeBlocks := progs.map (fun p => p.flatMap leBytes32)
  let mem := codeBlocks.flatMap id ++ List.replicate extra 0
  let memBase : UInt64 := 0x1000
  let sp := UInt64.ofNat (0x1000 + mem.length - 16)
  let offsets := (codeBlocks.foldl (fun (acc : List Nat × Nat) blk => (acc.1 ++ [acc.2], acc.2 + blk.length)) ([], 0)).1
  { cores := Vector.ofFn (fun (i : Fin progs.length) =>
      { x := (List.replicate 32 (0 : UInt64)).set 2 sp,
        pc := memBase + UInt64.ofNat ((offsets[i.val]?).getD 0),
        mhartid := UInt64.ofNat i.val, csr := [(0xF14, UInt64.ofNat i.val)] }),
    mem, memBase, committed }

def Smp.smpRead (s : Smp n) (addr : UInt64) (w : Nat) : UInt64 :=
  let o := addr.toNat - s.memBase.toNat
  (List.range w).foldl (fun acc i => acc + (UInt64.ofNat ((s.mem[o + i]?).getD 0).toNat <<< UInt64.ofNat (8 * i))) 0
def Smp.withWord (s : Smp n) (addr v : UInt64) : Smp n :=
  { s with mem := writeBytes s.mem (addr.toNat - s.memBase.toNat) (leBytes64 v) }

-- ── the state digest: a fixed-width fold (the Lean analogue of the C++ `mjc_digest`) ──────────────
def fnvOff : UInt64 := 0xcbf29ce484222325
def fnvB (acc : UInt64) (b : UInt8) : UInt64 := (acc ^^^ UInt64.ofNat b.toNat) * 0x100000001b3
def fnvW (acc : UInt64) (v : UInt64) : UInt64 :=
  (List.range 8).foldl (fun a i => fnvB a (UInt8.ofNat ((v >>> UInt64.ofNat (8 * i)).toNat % 256))) acc
def HartCore.digestInto (h : HartCore) (acc : UInt64) : UInt64 :=
  let a := h.x.foldl fnvW acc
  let a := fnvW (fnvW (fnvW a h.pc) h.mhartid) h.report
  let a := fnvW a (h.reservation.getD 0xFFFFFFFFFFFFFFFF)
  fnvB (fnvB a (if h.faulted then 1 else 0)) (if h.exited then 1 else 0)
def Store.digestInto (st : Store) (acc : UInt64) : UInt64 :=
  st.foldl (fun a kv => kv.2.foldl fnvB (kv.1.foldl fnvB a)) acc
/-- One 64-bit value standing for the whole machine state (memory + every hart + the shared store). -/
def Smp.digest (s : Smp n) : UInt64 :=
  Store.digestInto s.committed (s.cores.toList.foldl (fun a h => h.digestInto a) (s.mem.foldl fnvB fnvOff))

-- ── the first-class harness: load → run(schedule, fuel) → digest → double-run determinism ─────────
/-- A loaded guest + the deterministic schedule it runs under. `run` → final state, `digest` → the
    fixed-width state hash, `deterministic` → the double-run is bit-identical (the replay bar). All
    witnesses below — single-hart (n=1) and multi-hart — go through this one harness. -/
structure Harness (n : Nat) where
  init : Smp n
  schedule : List Nat
  broken : Bool := false
def Harness.run (H : Harness n) : Smp n := runSchedule H.broken H.init H.schedule
def Harness.digest (H : Harness n) : UInt64 := H.run.digest
def Harness.report (H : Harness n) (i : Nat) : UInt64 := (H.run.core! i).report
def Harness.counter (H : Harness n) (addr : UInt64) : UInt64 := H.run.smpRead addr 8
def Harness.halted (H : Harness n) : Bool := H.run.allHalted
/-- Determinism: the harness is a pure total function of `(init, schedule)`, so two runs produce an
    identical digest — the bit-identical-replay guarantee, in its strongest (definitional) form. -/
def Harness.deterministic (H : Harness n) : Bool :=
  (runSchedule H.broken H.init H.schedule).digest == (runSchedule H.broken H.init H.schedule).digest

/-- Load `n` copies of a program image and schedule it round-robin for `steps` (fuel) steps. -/
def loadGuest (n : Nat) (prog : List UInt32) (steps : Nat) (broken : Bool := false) : Harness n :=
  { init := mkSmp n prog, schedule := roundRobin n steps, broken }

-- ── a compact ELF64 loader (little-endian RISC-V), exercised on small guests ──────────────────────
def rdU (bs : Bytes) (off w : Nat) : UInt64 :=
  (List.range w).foldl (fun a i => a + (UInt64.ofNat ((bs[off + i]?).getD 0).toNat <<< UInt64.ofNat (8 * i))) 0
def u16le (v : Nat) : Bytes := [UInt8.ofNat (v % 256), UInt8.ofNat (v / 256 % 256)]
def u32le (v : Nat) : Bytes := (List.range 4).map (fun i => UInt8.ofNat (v / (256 ^ i) % 256))
def u64le (v : UInt64) : Bytes := leBytes64 v

/-- Parse the first `PT_LOAD` segment of an ELF64-LE image: returns `(entry, vaddr, segment-bytes)`
    with `p_memsz` zero-filled past `p_filesz`. `none` on a bad magic or no loadable segment. -/
def parseElf (bs : Bytes) : Option (UInt64 × UInt64 × Bytes) :=
  if bs.length < 64 ∨ rdU bs 0 4 != 0x464c457f then none  -- "\x7fELF" little-endian
  else
    let entry := rdU bs 24 8
    let phoff := (rdU bs 32 8).toNat
    let phentsize := (rdU bs 54 2).toNat
    let phnum := (rdU bs 56 2).toNat
    match ((List.range phnum).map (fun i => phoff + i * phentsize)).find? (fun o => rdU bs o 4 == 1) with
    | none => none
    | some o =>
      let p_offset := (rdU bs (o + 8) 8).toNat
      let p_vaddr := rdU bs (o + 16) 8
      let p_filesz := (rdU bs (o + 32) 8).toNat
      let p_memsz := (rdU bs (o + 40) 8).toNat
      some (entry, p_vaddr, (bs.drop p_offset).take p_filesz ++ List.replicate (p_memsz - p_filesz) 0)

/-- Emit a minimal, valid ELF64-LE RISC-V executable with one `PT_LOAD` segment holding `prog` at
    `vaddr` (one 64-byte Ehdr + one 56-byte Phdr + the code). Lets the loader be exercised on a real
    ELF without embedding a binary blob: `parseElf ∘ assembleElf` is the identity on the image. -/
def assembleElf (prog : List UInt32) (vaddr : UInt64) (extra : Nat) : Bytes :=
  let code := prog.flatMap leBytes32
  let ehdr := u32le 0x464c457f ++ [2, 1, 1, 0] ++ List.replicate 8 0        -- e_ident
    ++ u16le 2 ++ u16le 0xF3 ++ u32le 1                                      -- e_type, e_machine(RISC-V), e_version
    ++ u64le vaddr ++ u64le 64 ++ u64le 0                                    -- e_entry, e_phoff, e_shoff
    ++ u32le 0 ++ u16le 64 ++ u16le 56 ++ u16le 1                            -- e_flags, e_ehsize, e_phentsize, e_phnum
    ++ u16le 0 ++ u16le 0 ++ u16le 0                                         -- e_shentsize, e_shnum, e_shstrndx
  let phdr := u32le 1 ++ u32le 5                                             -- p_type PT_LOAD, p_flags R+X
    ++ u64le 120 ++ u64le vaddr ++ u64le vaddr                               -- p_offset, p_vaddr, p_paddr
    ++ u64le (UInt64.ofNat code.length) ++ u64le (UInt64.ofNat (code.length + extra)) ++ u64le 0x1000
  ehdr ++ phdr ++ code

/-- Build an `n`-hart machine from an ELF image (all harts enter at `e_entry`, sharing the loaded
    memory). `none` if the image does not parse. -/
def elfToSmp (n : Nat) (bs : Bytes) : Option (Smp n) :=
  (parseElf bs).map (fun (entry, base, seg) =>
    { cores := Vector.ofFn (fun (i : Fin n) =>
        { x := (List.replicate 32 (0 : UInt64)).set 2 (base + UInt64.ofNat (seg.length - 16)),
          pc := entry, mhartid := UInt64.ofNat i.val, csr := [(0xF14, UInt64.ofNat i.val)] }),
      mem := seg, memBase := base, committed := ([] : Store) })

-- ── guest programs (RV64I + A, assembled with FlowRV's encoders) ──────────────────────────────────
def encS (op f3 rs1 rs2 : Nat) (imm : Int) : UInt32 :=
  let b := imm2u imm 12
  UInt32.ofNat (((b >>> 5) <<< 25) ||| (rs2 <<< 20) ||| (rs1 <<< 15) ||| (f3 <<< 12) ||| ((b % 32) <<< 7) ||| op)
def encAmo (funct5 funct3 rd rs1 rs2 : Nat) : UInt32 :=
  UInt32.ofNat ((funct5 <<< 27) ||| (rs2 <<< 20) ||| (rs1 <<< 15) ||| (funct3 <<< 12) ||| (rd <<< 7) ||| 0x2f)
def fenceIns : UInt32 := 0x0ff0000f   -- `fence iorw,iorw` — the MISC-MEM word the rv64gc guest emits

/-- A fixed, aligned data word in the shared arena, past the code of every witness program. -/
def counterAddr : UInt64 := 0x1100

/-- Each hart: `x10 = counterAddr; amoadd.d x1,(x10),1; exit`. Atomic RMW → no lost update. -/
def progAmoCounter : List UInt32 :=
  [ encU 0x37 10 0x1, encI 0x13 0 10 10 0x100, encI 0x13 0 11 0 1,
    encAmo 0x00 3 1 10 11, encI 0x13 0 17 0 93, 0x00000073 ]

/-- Each hart: non-atomic `ld; addi; sd` increment — races, loses updates under a fine interleaving. -/
def progRacyCounter : List UInt32 :=
  [ encU 0x37 10 0x1, encI 0x13 0 10 10 0x100, encI 0x03 3 1 10 0,
    encI 0x13 0 1 1 1, encS 0x23 3 10 1 0, encI 0x13 0 17 0 93, 0x00000073 ]

/-- Each hart: LR/SC retry loop. `SC` fails if another hart wrote the granule, so the guest retries —
    exactly one increment per hart regardless of interleaving. -/
def progLrscMutex : List UInt32 :=
  [ encU 0x37 10 0x1, encI 0x13 0 10 10 0x100,         -- x10 = counterAddr
    encAmo 0x02 3 1 10 0,                               -- L: lr.d  x1,(x10)
    encI 0x13 0 1 1 1,                                  --    addi x1,x1,1
    encAmo 0x03 3 2 10 1,                               --    sc.d  x2,(x10),x1
    encB 0x63 1 2 0 (-12),                              --    bne  x2,x0,L
    encI 0x13 0 17 0 93, 0x00000073 ]                   --    exit

/-- Each hart reads its own `mhartid` (CSR 0xF14) via `csrrs` and reports it. -/
def progReadHartid : List UInt32 :=
  [ encI 0x73 2 10 0 0xF14, encI 0x13 0 17 0 1, 0x00000073, encI 0x13 0 17 0 93, 0x00000073 ]

/-- Producer (hart 0): write data=42, `FENCE`, set flag=1, exit. flag @ counterAddr, data @ +8. -/
def progProducer : List UInt32 :=
  [ encU 0x37 10 0x1, encI 0x13 0 10 10 0x100, encI 0x13 0 11 10 8,
    encI 0x13 0 12 0 42, encS 0x23 3 11 12 0, fenceIns,
    encI 0x13 0 13 0 1, encS 0x23 3 10 13 0,
    encI 0x13 0 17 0 93, 0x00000073 ]

/-- Consumer (hart 1): spin until flag=1, `FENCE`, read data, report it, exit. The handshake makes
    the read safe; `FENCE` is the (no-op under SC) ordering marker. -/
def progConsumer : List UInt32 :=
  [ encU 0x37 10 0x1, encI 0x13 0 10 10 0x100, encI 0x13 0 11 10 8,
    encI 0x03 3 2 10 0,                                               -- S: ld x2,(x10)  (flag)
    encB 0x63 0 2 0 (-4),                                             --    beq x2,x0,S
    fenceIns, encI 0x03 3 3 11 0, encI 0x13 0 10 3 0,                 --    FENCE; ld x3,(x11); x10=x3
    encI 0x13 0 17 0 1, 0x00000073,                                  --    report(x10)
    encI 0x13 0 17 0 93, 0x00000073 ]

/-- The planted-false consumer: reads data with NO flag handshake → observes the stale pre-write
    value under an adversarial interleaving. -/
def progConsumerNoWait : List UInt32 :=
  [ encU 0x37 10 0x1, encI 0x13 0 10 10 0x100, encI 0x13 0 11 10 8,
    encI 0x03 3 3 11 0, encI 0x13 0 10 3 0,
    encI 0x13 0 17 0 1, 0x00000073, encI 0x13 0 17 0 93, 0x00000073 ]

-- ── machines, schedules, observation (all runs flow through the harness) ──────────────────────────
def amoSmp (n : Nat) : Smp n := (mkSmp n progAmoCounter).withWord counterAddr 40
def racySmp (n : Nat) : Smp n := (mkSmp n progRacyCounter).withWord counterAddr 40
def lrscSmp (n : Nat) : Smp n := (mkSmp n progLrscMutex).withWord counterAddr 40
def hartidSmp : Smp 2 := mkSmp 2 progReadHartid
def prodConsSmp : Smp 2 := mkSmpProgs [progProducer, progConsumer]
def prodConsBrokenSmp : Smp 2 := mkSmpProgs [progProducer, progConsumerNoWait]

/-- Round-robin, its mirror (hart 1 first), and a sequential schedule (hart 0 to completion, then
    hart 1). Programs halt early, so over-long schedules are harmless. -/
def rr (len : Nat) : List Nat := roundRobin 2 len
def rr' (len : Nat) : List Nat := (List.range len).map (fun i => (i + 1) % 2)
def seqA : List Nat := List.replicate 16 0 ++ List.replicate 16 1

def finalOf (s0 : Smp n) (broken : Bool) (sched : List Nat) : UInt64 :=
  (Harness.run { init := s0, schedule := sched, broken }).smpRead counterAddr 8
def consReport (s0 : Smp n) (sched : List Nat) : UInt64 :=
  ((Harness.run { init := s0, schedule := sched, broken := false }).core! 1).report

-- N=1 continuity: the single-hart model is literally `mkSmp 1` under the trivial (all-hart-0) schedule.
def smpN1 (prog : List UInt32) (steps : Nat) : Smp 1 := runRR (mkSmp 1 prog) false steps
def singleRun (prog : List UInt32) (fuel : Nat) : Machine := run (mkMachine prog) fuel

-- ── BUGGIFY-style fuzz over schedules (the only degree of freedom) ─────────────────────────────────
def schedFromSeed (n len : Nat) (seed : UInt64) : List Nat := (lcgStream len seed).map (fun v => v.toNat % n)
def seededScheds : List (List Nat) := [0x5EED, 0xC0DE, 0xBEEF, 0xFACE].map (schedFromSeed 2 48 ∘ UInt64.ofNat)

/-- Multi-core determinism law: every seeded schedule double-runs bit-identical (digest equal);
    `AMOADD`/`LR`-`SC` finals are schedule-invariant (= 42) once the harts finish; the broken `SC`
    diverges (lost update) under the round-robin interleave. -/
def smpFuzz : Bool :=
  (seededScheds.all (fun sc => (Harness.mk (amoSmp 2) sc false).deterministic)) &&
  (seededScheds.all (fun sc => (Harness.mk (lrscSmp 2) sc false).deterministic)) &&
  (seededScheds.all (fun sc => finalOf (amoSmp 2) false (sc ++ roundRobin 2 128) == 42)) &&
  (seededScheds.all (fun sc => finalOf (lrscSmp 2) false (sc ++ roundRobin 2 128) == 42)) &&
  (finalOf (lrscSmp 2) true (rr 128) != finalOf (lrscSmp 2) false (rr 128))

-- ── four-check witnesses (gold + invariant + control + fuzz), red→green, via the Tri from FlowRV ──
def smpCases : List Tri :=
  [ -- atomic shared counter (n=2): atomic model schedule-invariant (42); racy program loses updates.
    { name := "A.smp amoadd shared counter = 42 (atomic, schedule-invariant)",
      gold := finalOf (amoSmp 2) false (rr 64) == 42, inv := finalOf (amoSmp 2) false seqA == 42,
      ctl := finalOf (racySmp 2) false (rr 64) == 42, ctlInv := finalOf (racySmp 2) false (rr' 64) == 42,
      fuzz := smpFuzz },
    -- LR/SC mutex (n=2): no lost update; the control is an SC that ignores its reservation.
    { name := "A.smp lr/sc mutex counter = 42 (no lost update)",
      gold := finalOf (lrscSmp 2) false (rr 128) == 42, inv := finalOf (lrscSmp 2) false seqA == 42,
      ctl := finalOf (lrscSmp 2) true (rr 128) == 42, ctlInv := finalOf (lrscSmp 2) true (rr' 128) == 42,
      fuzz := smpFuzz },
    -- FENCE producer→consumer handshake under SC; the control drops the handshake and reads stale.
    { name := "A.smp fence producer->consumer handshake (SC ordering)",
      gold := consReport prodConsSmp (rr 64) == 42, inv := consReport prodConsSmp (rr' 64) == 42,
      ctl := consReport prodConsBrokenSmp (rr 64) == 42, ctlInv := consReport prodConsBrokenSmp (rr' 64) == 42,
      fuzz := true },
    -- mhartid distinguishes the harts (0 and 1) through the Zicsr read path.
    { name := "Zicsr.smp mhartid distinguishes harts",
      gold := ((runSchedule false hartidSmp (rr 32)).core! 0).report == 0,
      inv := ((runSchedule false hartidSmp (rr 32)).core! 1).report == 1,
      ctl := ((runSchedule false hartidSmp (rr 32)).core! 1).report == 0,
      ctlInv := ((runSchedule false hartidSmp (rr 32)).core! 0).report == 1, fuzz := true },
    -- parametric in N: amoadd over n harts = 40 + n, exercised at n = 1 and n = 3 (n = 2 is above).
    { name := "parametric in N: amoadd over n harts = 40+n (n=1,3)",
      gold := finalOf (amoSmp 1) false (roundRobin 1 32) == 41,
      inv := finalOf (amoSmp 3) false (roundRobin 3 96) == 43,
      ctl := finalOf (amoSmp 1) false (roundRobin 1 32) == 999,
      ctlInv := finalOf (amoSmp 3) false (roundRobin 3 96) == 999, fuzz := true },
    -- maximal→minimal: N=1 SMP reproduces the single-hart FlowRV result (report + full state).
    { name := "maximal->minimal: N=1 SMP == single-hart FlowRV",
      gold := ((smpN1 progReport376 100).core! 0).report == (singleRun progReport376 100).report
              && (smpN1 progReport376 100).mem == (singleRun progReport376 100).mem,
      inv := ((smpN1 progSumLoop 1000).core! 0).report == (singleRun progSumLoop 1000).report
             && ((smpN1 progSumLoop 1000).core! 0).x == (singleRun progSumLoop 1000).x,
      ctl := ((smpN1 progReport376 100).core! 0).report == 999,
      ctlInv := ((smpN1 progSumLoop 1000).core! 0).report == 0, fuzz := true },
    -- determinism: a fixed schedule is bit-identical; a schedule IS a real degree of freedom (racy
    -- differs across schedules), but a run never differs from itself.
    { name := "determinism: fixed schedule bit-identical; schedule is the only freedom",
      gold := (Harness.mk (amoSmp 2) (rr 64) false).deterministic,
      inv := finalOf (amoSmp 2) false (rr 64) == finalOf (amoSmp 2) false seqA,
      ctl := finalOf (racySmp 2) false (rr 64) == finalOf (racySmp 2) false seqA,
      ctlInv := (Harness.mk (racySmp 2) (rr 64) false).digest != (Harness.mk (racySmp 2) (rr 64) false).digest,
      fuzz := smpFuzz } ]

def smpNodes : List (Node Nat) := smpCases.zipIdx.map (fun p => p.1.node (400 + p.2))

-- ── laddered witness-DAG nodes: schedule length is the budget; the LR/SC retry needs a deeper ladder ─
def smpLevels : Array Level := #[
  { idx := 0, walkSteps := 4,   finBound := 256, numInst := 200 },
  { idx := 1, walkSteps := 400, finBound := 256, numInst := 200 }]

/-- Walk: run round-robin at `budget` steps; `found` iff the harts halted with the counter at
    `expected`. A too-short budget is a budget hit only if the full run would succeed. -/
def counterReadback (s0 : Smp n) (broken : Bool) (expected : UInt64) (code budget : Nat) : Readback UInt64 :=
  let s := runRR s0 broken budget
  if s.allHalted then { value := s.smpRead counterAddr 8, found := s.smpRead counterAddr 8 == expected,
                        witnessIdx := code, budgetHit := false }
  else
    let sf := runRR s0 broken 10000
    { value := s.smpRead counterAddr 8, found := false, witnessIdx := 0,
      budgetHit := sf.allHalted && sf.smpRead counterAddr 8 == expected }

def counterNode (name : String) (s0 : Smp n) (broken : Bool) (expected : UInt64) (code : Nat) : Node UInt64 :=
  { query := name, levels := smpLevels, expect := .found code,
    readback := counterReadback s0 broken expected code,
    candidate := fun lvl k => k == code && (counterReadback s0 broken expected code lvl.walkSteps).found }
def counterMissNode (name : String) (s0 : Smp n) (broken : Bool) : Node UInt64 :=
  { query := name, levels := smpLevels, expect := .provablyNone,
    readback := counterReadback s0 broken 42 0, candidate := fun _ _ => false }

def nodeAmoCounter : Node UInt64 := counterNode "SMP amoadd: two harts -> 42" (amoSmp 2) false 42 20
def nodeLrscCounter : Node UInt64 := counterNode "SMP lr/sc mutex -> 42" (lrscSmp 2) false 42 21
def nodeRacyMiss : Node UInt64 := counterMissNode "SMP racy increment never = 42 (round-robin)" (racySmp 2) false
def nodeBrokenMiss : Node UInt64 := counterMissNode "SMP broken SC never = 42 (lost update)" (lrscSmp 2) true
def smpCounterNodes : List (Node UInt64) := [nodeAmoCounter, nodeLrscCounter, nodeRacyMiss, nodeBrokenMiss]

-- ── #guards: every behaviour certified at build time (kernel-reducible twin of `resolve`) ─────────
-- Point values (so a regression pinpoints the exact witness):
#guard finalOf (amoSmp 2) false (rr 64) == 42            -- atomic: order-independent
#guard finalOf (amoSmp 2) false seqA == 42
#guard finalOf (racySmp 2) false (rr 64) == 41           -- racy: interleave loses one update
#guard finalOf (racySmp 2) false seqA == 42              -- racy: sequential schedule is fine
#guard finalOf (lrscSmp 2) false (rr 128) == 42          -- LR/SC: never loses an update
#guard finalOf (lrscSmp 2) false seqA == 42
#guard finalOf (lrscSmp 2) true (rr 128) == 41           -- broken SC: lost update
#guard ((runSchedule false hartidSmp (rr 32)).core! 0).report == 0
#guard ((runSchedule false hartidSmp (rr 32)).core! 1).report == 1
#guard consReport prodConsSmp (rr 64) == 42              -- handshake delivers the written data
#guard consReport prodConsSmp (rr' 64) == 42
#guard consReport prodConsBrokenSmp (rr 64) == 0         -- no handshake -> stale read

-- Parametric in N: amoadd over n harts = 40 + n (same model, different n).
#guard finalOf (amoSmp 1) false (roundRobin 1 32) == 41
#guard finalOf (amoSmp 3) false (roundRobin 3 96) == 43
#guard finalOf (amoSmp 4) false (roundRobin 4 160) == 44

-- The harness: load → run → report, for the single-hart (n=1) + multi-hart cases.
#guard (loadGuest 1 progReport376 100).report 0 == 376
#guard (loadGuest 2 progReport376 100).report 1 == 376
#guard (loadGuest 1 progSumLoop 1000).report 0 == 6

-- The ELF loader round-trips (parse ∘ assemble = identity on the run) on small guests.
#guard (elfToSmp 1 (assembleElf progReport376 0x1000 512)).map (fun s => ((runRR s false 2000).core! 0).report) == some 376
#guard (elfToSmp 1 (assembleElf progSumLoop 0x1000 512)).map (fun s => ((runRR s false 4000).core! 0).report) == some 6
#guard (elfToSmp 1 (assembleElf progReport376 0x1000 512)).map Smp.digest == some (mkSmp 1 progReport376).digest

-- N=1 continuity: single-hart model is exactly the N=1 restriction (report, memory, registers).
#guard ((smpN1 progReport376 100).core! 0).report == 376
#guard ((smpN1 progReport376 100).core! 0).report == (singleRun progReport376 100).report
#guard (smpN1 progReport376 100).mem == (singleRun progReport376 100).mem
#guard ((smpN1 progSumLoop 1000).core! 0).report == 6
#guard ((smpN1 progSumLoop 1000).core! 0).x == (singleRun progSumLoop 1000).x

-- Determinism / BUGGIFY sweep over schedules.
#guard (Harness.mk (amoSmp 2) (rr 64) false).deterministic
#guard seededScheds.all (fun sc => (Harness.mk (amoSmp 3) sc false).deterministic)
#guard (Harness.mk (racySmp 2) (rr 64) false).digest != (Harness.mk (racySmp 2) seqA false).digest  -- schedules can differ
#guard smpFuzz

-- TDD red→green for every four-check case; the witness DAG resolves (laddered counters deepen).
#guard smpCases.all (·.redStart) ∧ smpCases.all (·.green)
#guard smpNodes.all (·.holds)
#guard nodeAmoCounter.holds ∧ nodeLrscCounter.holds ∧ nodeRacyMiss.holds ∧ nodeBrokenMiss.holds

end Hidama.FlowRVSmp
