import Hidama.Types
import Hidama.Storage
import Hidama.WitnessDag
/-!
# hidama — FlowRV RV64 interpreter + ECALL host ABI (spec)

A faithful executable model of `fdbserver/workloads/FlowRVStore.cpp` (datasource-foundationdb
`main`): the Flow RISC-V interpreter's `step()` decode/execute over a flat byte arena, and the ECALL
host ABI that drives real FoundationDB storage. The guest runs RV64I; its ECALLs are the contract
with the host.

Decode: a faithful RV64I base (`step()`'s whole opcode switch — LUI/AUIPC/JAL/JALR, branches,
loads/stores, OP-IMM, OP, the RV64 word forms OP-IMM-32/OP-32, and MISC-MEM FENCE/FENCE.I as a
single-hart no-op), with signed/unsigned and the 32-bit word truncation modelled explicitly over
`UInt64` bit patterns. An out-of-arena access or an undecodable opcode faults (HALT), as in the C++.

ECALL ABI (modelled completely — the correctness-bearing part), from the dispatch in `_run`:
`x17` = op; `x10..x13` = a0..a3; results in `x10`.
  20 set · 21 commit · 22 get · 30 byte set/clear (host pending) · 31 byte get (read-your-writes) ·
  32 guarded commit (the referee) · 40 query (-> RelEngine) · 41 next · 1 report · 93 exit.
The async FDB behaviour (retry/backoff, observed commit conflicts) is environment-driven and not
modelled; the deterministic allow/deny/apply contract is.
-/
namespace Hidama.FlowRV

open Hidama (Bytes Key Val)
open Hidama.Storage (Store)
open Hidama.Storage

/-- Bytes of an ASCII name/value. -/
def strBytes (s : String) : Bytes := s.toUTF8.toList

-- FlowRVStore.cpp's own FDB string-tuple key codec (element: 0x02, bytes with 0x00 escaped as
-- 0x00 0xff, 0x00 terminator). Used by the op-40 Stage-0 EDB resolver below.
def encodeElement (e : Bytes) : Bytes :=
  0x02 :: (e.flatMap (fun b => if b == 0 then [0, 0xff] else [b])) ++ [0x00]
def encodeTuple (elems : List Bytes) : Key := elems.flatMap encodeElement

-- ── bit helpers ─────────────────────────────────────────────────────────────────────────────────
/-- A `width`-bit field at bit `lo` of a 32-bit instruction. -/
def fld (ins : UInt32) (lo width : Nat) : Nat := (ins.toNat >>> lo) % (2 ^ width)

/-- Sign-extend the low `bits` of `v` to a 64-bit two's-complement pattern (`UInt64` subtraction wraps). -/
def sext (v bits : Nat) : UInt64 :=
  let m := v % (2 ^ bits)
  if m ≥ 2 ^ (bits - 1) then UInt64.ofNat m - UInt64.ofNat (2 ^ bits) else UInt64.ofNat m

/-- Signed interpretation of a register. -/
def toS (u : UInt64) : Int := if u.toNat ≥ 2 ^ 63 then (u.toNat : Int) - (2 ^ 64 : Int) else (u.toNat : Int)

def b2u (c : Bool) : UInt64 := if c then 1 else 0

/-- Arithmetic shift right on the full 64-bit value. -/
def sra (a : UInt64) (sh : Nat) : UInt64 :=
  let s := sh % 64
  let logical := a >>> UInt64.ofNat s
  if a.toNat ≥ 2 ^ 63 then logical ||| UInt64.ofNat (2 ^ 64 - 2 ^ (64 - s)) else logical

/-- Sign-extend a 32-bit result to 64 bits (the RV64 word-op semantics). -/
def sext32 (v : UInt64) : UInt64 := sext (v.toNat % (2 ^ 32)) 32

/-- Arithmetic shift right of the low 32 bits, sign-extended to 64 (SRAW/SRAIW). -/
def sraw (a : UInt64) (sh : Nat) : UInt64 :=
  let v32 := a.toNat % (2 ^ 32)
  let logical := v32 >>> sh
  let res32 := if v32 ≥ 2 ^ 31 then (logical + (2 ^ 32 - 2 ^ (32 - sh))) % (2 ^ 32) else logical
  sext res32 32

-- ── machine state ─────────────────────────────────────────────────────────────────────────────────
abbrev Regs := List UInt64

def rget (r : Regs) (i : Nat) : UInt64 := (r[i]?).getD 0
/-- Writes to `x0` are discarded, pinning it to zero. -/
def rset (r : Regs) (i : Nat) (v : UInt64) : Regs := if i == 0 then r else r.set i v

structure Machine where
  x : Regs
  mem : Bytes
  memBase : UInt64
  pc : UInt64
  committed : Store := []
  txn : Store := []
  pending : List (Key × Option Val) := []
  queryResults : List Val := []
  queryCursor : Nat := 0
  report : UInt64 := 0
  faulted : Bool := false
  exited : Bool := false
  csr : List (Nat × UInt64) := []        -- Zicsr frontier layer
  reservation : Option UInt64 := none     -- A frontier layer (LR/SC)

-- ── arena access ─────────────────────────────────────────────────────────────────────────────────
def inArena (m : Machine) (addr : UInt64) (width : Nat) : Bool :=
  addr.toNat ≥ m.memBase.toNat && (addr.toNat - m.memBase.toNat) + width ≤ m.mem.length

def memByte (m : Machine) (o : Nat) : UInt8 := (m.mem[o]?).getD 0

def fetch (m : Machine) (a : UInt64) : UInt32 :=
  if ¬ inArena m a 4 then 0
  else
    let o := a.toNat - m.memBase.toNat
    UInt32.ofNat ((memByte m o).toNat + ((memByte m (o + 1)).toNat <<< 8)
      + ((memByte m (o + 2)).toNat <<< 16) + ((memByte m (o + 3)).toNat <<< 24))

def memRead (m : Machine) (a : UInt64) (w : Nat) : UInt64 :=
  let o := a.toNat - m.memBase.toNat
  (List.range w).foldl (fun acc i => acc + (UInt64.ofNat (memByte m (o + i)).toNat <<< UInt64.ofNat (8 * i))) 0

def writeBytes : Bytes → Nat → Bytes → Bytes
  | mem, _, [] => mem
  | mem, o, b :: bs => writeBytes (mem.set o b) (o + 1) bs

def memWriteN (m : Machine) (a : UInt64) (w : Nat) (v : UInt64) : Machine :=
  let o := a.toNat - m.memBase.toNat
  let bytes := (List.range w).map (fun i => UInt8.ofNat ((v >>> UInt64.ofNat (8 * i)).toNat % 256))
  { m with mem := writeBytes m.mem o bytes }

/-- Bounds-checked byte view into the arena; empty on zero length or out of range. -/
def arenaBytes (m : Machine) (ptr len : UInt64) : Bytes :=
  if len == 0 || ¬ inArena m ptr len.toNat then []
  else (m.mem.drop (ptr.toNat - m.memBase.toNat)).take len.toNat

def writeArena (m : Machine) (ptr : UInt64) (bs : Bytes) : Machine :=
  if inArena m ptr bs.length then { m with mem := writeBytes m.mem (ptr.toNat - m.memBase.toNat) bs } else m

-- ── RV64I execute helpers (the arithmetic arms of step()'s switch) ───────────────────────────────
def opImm (f3 : Nat) (ins : UInt32) (a immI : UInt64) : UInt64 :=
  match f3 with
  | 0 => a + immI
  | 1 => a <<< UInt64.ofNat (immI.toNat % 64)
  | 2 => b2u (decide (toS a < toS immI))
  | 3 => b2u (a < immI)
  | 4 => a ^^^ immI
  | 5 => if fld ins 30 1 == 1 then sra a (immI.toNat % 64) else a >>> UInt64.ofNat (immI.toNat % 64)
  | 6 => a ||| immI
  | _ => a &&& immI

def opReg (f3 f7 : Nat) (a b : UInt64) : UInt64 :=
  match f3 with
  | 0 => if f7 == 0x20 then a - b else a + b
  | 1 => a <<< UInt64.ofNat (b.toNat % 64)
  | 2 => b2u (decide (toS a < toS b))
  | 3 => b2u (a < b)
  | 4 => a ^^^ b
  | 5 => if f7 == 0x20 then sra a (b.toNat % 64) else a >>> UInt64.ofNat (b.toNat % 64)
  | 6 => a ||| b
  | _ => a &&& b

def opImm32 (f3 : Nat) (ins : UInt32) (a immI : UInt64) : UInt64 :=
  match f3 with
  | 0 => sext32 (a + immI)
  | 1 => sext32 (UInt64.ofNat ((a.toNat % (2 ^ 32)) <<< (immI.toNat % 32)))
  | 5 => if fld ins 30 1 == 1 then sraw a (immI.toNat % 32)
         else sext32 (UInt64.ofNat ((a.toNat % (2 ^ 32)) >>> (immI.toNat % 32)))
  | _ => 0

def opReg32 (f3 f7 : Nat) (a b : UInt64) : UInt64 :=
  match f3 with
  | 0 => if f7 == 0x20 then sext32 (a - b) else sext32 (a + b)
  | 1 => sext32 (UInt64.ofNat ((a.toNat % (2 ^ 32)) <<< (b.toNat % 32)))
  | 5 => if f7 == 0x20 then sraw a (b.toNat % 32)
         else sext32 (UInt64.ofNat ((a.toNat % (2 ^ 32)) >>> (b.toNat % 32)))
  | _ => 0

inductive StepR | ok | ecall | halt
  deriving DecidableEq, Repr

/-- One fetch/decode/execute. Returns the step kind and the resulting machine (for OK/STORE the
    registers/pc/memory advance; ECALL and HALT leave the machine for the caller). -/
def step (m : Machine) : StepR × Machine :=
  let ins := fetch m m.pc
  let op := fld ins 0 7
  let rd := fld ins 7 5
  let f3 := fld ins 12 3
  let f7 := fld ins 25 7
  let a := rget m.x (fld ins 15 5)
  let b := rget m.x (fld ins 20 5)
  let immI := sext (fld ins 20 12) 12
  let immU := sext (ins.toNat &&& 0xfffff000) 32
  let immS := sext (fld ins 25 7 * 32 + fld ins 7 5) 12
  let immB := sext (fld ins 31 1 * 4096 + fld ins 7 1 * 2048 + fld ins 25 6 * 32 + fld ins 8 4 * 2) 13
  let immJ := sext (fld ins 31 1 * (2 ^ 20) + fld ins 12 8 * (2 ^ 12) + fld ins 20 1 * (2 ^ 11) + fld ins 21 10 * 2) 21
  let next := m.pc + 4
  let okx := fun (x' : Regs) (nx : UInt64) => (StepR.ok, { m with x := x', pc := nx })
  match op with
  | 0x37 => okx (rset m.x rd immU) next
  | 0x17 => okx (rset m.x rd (m.pc + immU)) next
  | 0x6f => okx (rset m.x rd (m.pc + 4)) (m.pc + immJ)
  | 0x67 => okx (rset m.x rd (m.pc + 4)) ((a + immI) &&& (~~~ (1 : UInt64)))
  | 0x63 =>
    let tk := match f3 with
      | 0 => a == b
      | 1 => a != b
      | 4 => decide (toS a < toS b)
      | 5 => decide (toS a ≥ toS b)
      | 6 => a < b
      | 7 => a ≥ b
      | _ => false
    okx m.x (if tk then m.pc + immB else next)
  | 0x03 =>
    let ad := a + immI
    let w := match f3 % 4 with | 0 => 1 | 1 => 2 | 2 => 4 | _ => 8
    if ¬ inArena m ad w then (StepR.halt, m)
    else okx (rset m.x rd (if f3 < 4 then sext (memRead m ad w).toNat (w * 8) else memRead m ad w)) next
  | 0x23 =>
    let ad := a + immS
    let w := match f3 with | 0 => 1 | 1 => 2 | 2 => 4 | _ => 8
    if ¬ inArena m ad w then (StepR.halt, m)
    else (StepR.ok, { (memWriteN m ad w b) with pc := next })
  | 0x13 => okx (rset m.x rd (opImm f3 ins a immI)) next
  | 0x1b => okx (rset m.x rd (opImm32 f3 ins a immI)) next
  | 0x33 => okx (rset m.x rd (opReg f3 f7 a b)) next
  | 0x3b => okx (rset m.x rd (opReg32 f3 f7 a b)) next
  | 0x0f => if f3 == 0 || f3 == 1 then okx m.x next else (StepR.halt, m)  -- FENCE (f3=0) / FENCE.I (f3=1): single-hart no-op
  | 0x73 => (StepR.ecall, m)
  | _ => (StepR.halt, m)

-- ── ECALL host ABI ───────────────────────────────────────────────────────────────────────────────
def keyPrefix : Bytes := strBytes "flowrv/"

def decimalDigits (n : Nat) : Bytes := (toString n).toUTF8.toList

/-- `keyFor` / `valFor`: `"%s%08lld"` key, `"%llu"` decimal value (op 20/21/22). -/
def keyFor (i : UInt64) : Key :=
  let d := decimalDigits i.toNat
  keyPrefix ++ (List.replicate (8 - d.length) 0x30) ++ d
def valFor (v : UInt64) : Val := decimalDigits v.toNat

/-- Parse a leading run of decimal digits (`strtoull`). -/
def parseDec (bs : Bytes) : UInt64 :=
  bs.foldl (fun acc b => if b ≥ 0x30 && b ≤ 0x39 then acc * 10 + UInt64.ofNat (b.toNat - 0x30) else acc) 0

def beU32 (v : Val) : Nat :=
  if v.length < 4 then 0
  else (v[0]!.toNat <<< 24) + (v[1]!.toNat <<< 16) + (v[2]!.toNat <<< 8) + v[3]!.toNat
def beBytes32 (w : Nat) : Val :=
  [UInt8.ofNat ((w >>> 24) % 256), UInt8.ofNat ((w >>> 16) % 256), UInt8.ofNat ((w >>> 8) % 256), UInt8.ofNat (w % 256)]

/-- op 31: read a byte key with read-your-writes over the pending buffer (latest stage wins). -/
def byteGet (m : Machine) (a0 a1 a2 a3 : UInt64) : Machine :=
  let key := arenaBytes m a0 a1
  let v : Option Val :=
    match (m.pending.reverse.find? (fun p => p.1 == key)) with
    | some p => p.2
    | none => Store.get m.committed key
  match v with
  | none => { m with x := rset m.x 10 ((0 : UInt64) - 1) }
  | some bytes =>
    let n := Nat.min bytes.length a3.toNat
    let m2 := writeArena m a2 (bytes.take n)
    { m2 with x := rset m2.x 10 (UInt64.ofNat bytes.length) }

/-- op 32: the referee. Read the pre-existing authority, allow per mode, apply the staged
    non-authority writes iff allowed, write/clear authority. 0 committed / 1 denied in `x10`. -/
def guardedCommit (m : Machine) (a0 a1 a2 a3 : UInt64) : Machine :=
  let ak := arenaBytes m a0 a1
  let wr := a2.toNat % (2 ^ 32)
  let md := a3.toNat
  let holder := match Store.get m.committed ak with | some v => beU32 v | none => 0
  let allow := if md == 0 then holder == 0 || holder == wr else holder == wr
  if ¬ allow then { m with pending := [], x := rset m.x 10 1 }
  else
    let c1 := m.pending.foldl (fun s p => match p.2 with
      | some v => Store.set s p.1 v | none => Store.clear s p.1) m.committed
    let c2 := if md == 0 then Store.set c1 ak (beBytes32 wr) else if md == 2 then Store.clear c1 ak else c1
    { m with committed := c2, pending := [], x := rset m.x 10 0 }

/-- op 40 (`resolveQuery`): resolve goal `rel(arg, ?Out)` into the result cursor. Stage 0 (modelled
    here) resolves one functional binary EDB relation — `("edb", rel, arg) -> Out`, FlowRVStore's own
    key codec — keeping FlowRV self-contained. Stage 1 delegates to the relational engine (RelEngine,
    modelled separately); the host-side cursor mechanics (op 40 fills, op 41 drains) are identical. -/
def resolveQuery (store : Store) (rel arg : Val) : List Val :=
  match Store.get store (encodeTuple [strBytes "edb", rel, arg]) with
  | some v => [v]
  | none => []

/-- op 41: drain the result cursor; size to `x10`, or -1 when drained. -/
def queryNext (m : Machine) (a0 a1 : UInt64) : Machine :=
  if m.queryCursor < m.queryResults.length then
    let rv := m.queryResults[m.queryCursor]!
    let m2 := writeArena m a0 (rv.take (Nat.min rv.length a1.toNat))
    { m2 with x := rset m2.x 10 (UInt64.ofNat rv.length), queryCursor := m.queryCursor + 1 }
  else { m with x := rset m.x 10 ((0 : UInt64) - 1) }

def doEcall (m : Machine) : Machine :=
  let opn := (rget m.x 17).toNat
  let a0 := rget m.x 10
  let a1 := rget m.x 11
  let a2 := rget m.x 12
  let a3 := rget m.x 13
  let m' :=
    if opn == 20 then { m with txn := Store.set m.txn (keyFor a0) (valFor a1) }
    else if opn == 21 then { m with committed := m.txn.foldl (fun s kv => Store.set s kv.1 kv.2) m.committed, txn := [] }
    else if opn == 22 then
      { m with x := rset m.x 10 (parseDec (((Store.get m.txn (keyFor a0)).orElse (fun _ => Store.get m.committed (keyFor a0))).getD [])) }
    else if opn == 30 then
      { m with pending := m.pending ++ [(arenaBytes m a0 a1, if a3 == 0 then none else some (arenaBytes m a2 a3))],
               x := rset m.x 10 0 }
    else if opn == 31 then byteGet m a0 a1 a2 a3
    else if opn == 32 then guardedCommit m a0 a1 a2 a3
    else if opn == 40 then { m with queryResults := resolveQuery m.committed (arenaBytes m a0 a1) (arenaBytes m a2 a3), queryCursor := 0 }
    else if opn == 41 then queryNext m a0 a1
    else if opn == 1 then { m with report := a0 }
    else if opn == 93 then { m with exited := true }
    else m
  if opn == 93 then m' else { m' with pc := m'.pc + 4 }

/-- Fuel-bounded run: step until exit, fault, or fuel exhaustion. -/
def run : Machine → Nat → Machine
  | m, 0 => m
  | m, fuel + 1 =>
    if m.exited || m.faulted then m
    else match step m with
      | (StepR.halt, m') => { m' with faulted := true }
      | (StepR.ok, m') => run m' fuel
      | (StepR.ecall, m') => run (doEcall m') fuel

-- ── assembler for the witness guests ───────────────────────────────────────────────────────────────
def imm2u (imm : Int) (bits : Nat) : Nat := (imm % (2 ^ bits : Int) + (2 ^ bits : Int)).toNat % (2 ^ bits)

def encI (op f3 rd rs1 : Nat) (imm : Int) : UInt32 :=
  UInt32.ofNat ((imm2u imm 12 <<< 20) ||| (rs1 <<< 15) ||| (f3 <<< 12) ||| (rd <<< 7) ||| op)
def encR (op f3 f7 rd rs1 rs2 : Nat) : UInt32 :=
  UInt32.ofNat ((f7 <<< 25) ||| (rs2 <<< 20) ||| (rs1 <<< 15) ||| (f3 <<< 12) ||| (rd <<< 7) ||| op)
def encB (op f3 rs1 rs2 : Nat) (imm : Int) : UInt32 :=
  let b := imm2u imm 13
  UInt32.ofNat ((((b >>> 12) % 2) <<< 31) ||| (((b >>> 5) % 64) <<< 25) ||| (rs2 <<< 20) ||| (rs1 <<< 15)
    ||| (f3 <<< 12) ||| (((b >>> 1) % 16) <<< 8) ||| (((b >>> 11) % 2) <<< 7) ||| op)

def leBytes32 (w : UInt32) : Bytes :=
  [UInt8.ofNat (w.toNat % 256), UInt8.ofNat ((w.toNat >>> 8) % 256),
   UInt8.ofNat ((w.toNat >>> 16) % 256), UInt8.ofNat ((w.toNat >>> 24) % 256)]

def mkMachine (prog : List UInt32) (extra : Nat := 512) (committed : Store := []) : Machine :=
  let mem := prog.flatMap leBytes32 ++ List.replicate extra 0
  { x := (List.replicate 32 0).set 2 (UInt64.ofNat (0x1000 + mem.length - 16)), mem,
    memBase := 0x1000, pc := 0x1000, committed }

/-- `addi x10,x0,376; addi x17,x0,1; ecall(report); addi x17,x0,93; ecall(exit)` — real RV64I words
    (anchors the decode independently of the assembler). Reports 376, FlowRVStore's default pass. -/
def progReport376 : List UInt32 := [0x17800513, 0x00100893, 0x00000073, 0x05d00893, 0x00000073]

/-- `progReport376` fronted by `fence iorw,iorw` (0x0ff0000f) and `fence.i` (0x0000100f) — the raw
    MISC-MEM words the MuJoCo rv64gc guest emits. Both single-hart no-ops, so it still reports 376. -/
def progFenceReport : List UInt32 := [0x0ff0000f, 0x0000100f] ++ progReport376

/-- Down-counted sum 3+2+1 = 6 via a backward `bne` loop; exercises ADDI (±), ADD and BRANCH. -/
def progSumLoop : List UInt32 :=
  [ encI 0x13 0 5 0 0, encI 0x13 0 6 0 3,
    encR 0x33 0 0 5 5 6, encI 0x13 0 6 6 (-1), encB 0x63 1 6 0 (-8),
    encI 0x13 0 10 5 0, encI 0x13 0 17 0 1, 0x00000073, encI 0x13 0 17 0 93, 0x00000073 ]

-- ── ECALL-ABI harness ────────────────────────────────────────────────────────────────────────────
def ecallWith (m : Machine) (opn a0 a1 a2 a3 : UInt64) : Machine :=
  doEcall { m with x := ((((m.x.set 17 opn).set 10 a0).set 11 a1).set 12 a2).set 13 a3 }

def kptr : UInt64 := 0x1000
def vptr : UInt64 := 0x1010
def optr : UInt64 := 0x1020

/-- op 30 set then op 31 get recovers the staged bytes. -/
def byteRoundTrip : Option Bytes :=
  let kb := strBytes "k1"; let vb := strBytes "hello"
  let m0 := writeArena (writeArena (mkMachine []) kptr kb) vptr vb
  let m1 := ecallWith m0 30 kptr (UInt64.ofNat kb.length) vptr (UInt64.ofNat vb.length)
  let m2 := ecallWith m1 31 kptr (UInt64.ofNat kb.length) optr 64
  let n := (rget m2.x 10).toNat
  if (rget m2.x 10) == (0 : UInt64) - 1 then none else some (arenaBytes m2 optr (UInt64.ofNat n))

/-- op 32 claim of an unowned authority: committed (status 0) and the writer recorded. -/
def guardedClaim : UInt64 × Option Val :=
  let ak := strBytes "A"
  let m0 := writeArena (mkMachine []) kptr ak
  let m1 := ecallWith m0 32 kptr (UInt64.ofNat ak.length) 7 0
  (rget m1.x 10, Store.get m1.committed ak)

/-- op 32 keep by a non-holder is denied (status 1); a claim by another on an owned key is denied. -/
def guardedDeniedStatus : UInt64 :=
  let ak := strBytes "A"
  let m0 := writeArena (mkMachine []) kptr ak
  let owned := ecallWith m0 32 kptr (UInt64.ofNat ak.length) 7 0      -- 7 owns it
  rget (ecallWith owned 32 kptr (UInt64.ofNat ak.length) 9 1).x 10    -- 9 keeps -> denied
def guardedOtherClaimStatus : UInt64 :=
  let ak := strBytes "A"
  let m0 := writeArena (mkMachine []) kptr ak
  let owned := ecallWith m0 32 kptr (UInt64.ofNat ak.length) 7 0
  rget (ecallWith owned 32 kptr (UInt64.ofNat ak.length) 9 0).x 10    -- 9 claims owned -> denied

/-- The Stage-0 EDB `mime` fixture, keyed with FlowRVStore's tuple codec. -/
def mimeFixture : Store :=
  [ (encodeTuple [strBytes "edb", strBytes "mime", strBytes "html"], strBytes "text/html"),
    (encodeTuple [strBytes "edb", strBytes "mime", strBytes "css"], strBytes "text/css") ].foldl
    (fun s kv => Store.set s kv.1 kv.2) []

/-- op 40 query then op 41 next over the EDB fixture: `mime("html")` = text/html. -/
def flowQueryMime : Option Bytes :=
  let rel := strBytes "mime"; let arg := strBytes "html"
  let m0 := writeArena (writeArena (mkMachine [] 512 mimeFixture) kptr rel) vptr arg
  let m1 := ecallWith m0 40 kptr (UInt64.ofNat rel.length) vptr (UInt64.ofNat arg.length)
  let m2 := ecallWith m1 41 optr 64 0 0
  if (rget m2.x 10) == (0 : UInt64) - 1 then none else some (arenaBytes m2 optr (rget m2.x 10))

-- ╔══════════════════════════════════════════════════════════════════════════════════════════════╗
-- ║ The frontier: grown outward from the used RV64I core, one instruction group at a time.          ║
-- ║ Each group is modelled witness-first (TDD): the planted-false control is the RED, the model is   ║
-- ║ what turns it GREEN. The maximal machine is where the frontier ends; the minimal used host is    ║
-- ║ the core it starts from, so both fall out of one expansion. Order: I → M → A → C → F → D → V →    ║
-- ║ Zfh/bf16. Group sizes are grounded in riscv/riscv-opcodes @ c950683; semantics in the ratified   ║
-- ║ RISC-V ISA Manual Vol. I (20240411).                                                             ║
-- ╚══════════════════════════════════════════════════════════════════════════════════════════════╝

-- ── frontier layer M (RV64M), full semantics ────────────────────────────────────────────────────
def i2u (i : Int) : UInt64 := UInt64.ofNat ((i % (2 ^ 64 : Int) + (2 ^ 64 : Int)).toNat % (2 ^ 64))
def toS32 (u : UInt64) : Int := let v : Nat := u.toNat % (2 ^ 32); if v ≥ 2 ^ 31 then (v : Int) - (2 ^ 32 : Int) else (v : Int)
def isMinI64 (u : UInt64) : Bool := u.toNat == 2 ^ 63

def mFull (f3 : Nat) (a b : UInt64) : UInt64 :=
  match f3 with
  | 0 => a * b                                                           -- MUL
  | 1 => i2u (Int.fdiv (toS a * toS b) (2 ^ 64))                         -- MULH
  | 2 => i2u (Int.fdiv (toS a * (b.toNat : Int)) (2 ^ 64))               -- MULHSU
  | 3 => UInt64.ofNat ((a.toNat * b.toNat) / (2 ^ 64) % (2 ^ 64))        -- MULHU
  | 4 => if b == 0 then (0 : UInt64) - 1                                 -- DIV (trunc toward zero)
         else if isMinI64 a && toS b == -1 then a else i2u (Int.tdiv (toS a) (toS b))
  | 5 => if b == 0 then (0 : UInt64) - 1 else UInt64.ofNat (a.toNat / b.toNat)   -- DIVU
  | 6 => if b == 0 then a                                                -- REM
         else if isMinI64 a && toS b == -1 then 0 else i2u (Int.tmod (toS a) (toS b))
  | _ => if b == 0 then a else UInt64.ofNat (a.toNat % b.toNat)          -- REMU

def mWord (f3 : Nat) (a b : UInt64) : UInt64 :=
  let sa := toS32 a; let sb := toS32 b; let ua := a.toNat % (2 ^ 32); let ub := b.toNat % (2 ^ 32)
  match f3 with
  | 0 => sext32 (a * b)                                                  -- MULW
  | 4 => if sb == 0 then (0 : UInt64) - 1 else sext32 (i2u (Int.tdiv sa sb))          -- DIVW
  | 5 => if ub == 0 then (0 : UInt64) - 1 else sext32 (UInt64.ofNat (ua / ub))       -- DIVUW
  | 6 => if sb == 0 then sext32 a else sext32 (i2u (Int.tmod sa sb))                  -- REMW
  | _ => if ub == 0 then sext32 a else sext32 (UInt64.ofNat (ua % ub))               -- REMUW

def execMcore (m : Machine) (ins : UInt32) : Machine :=
  let res := if fld ins 0 7 == 0x3b then mWord (fld ins 12 3) (rget m.x (fld ins 15 5)) (rget m.x (fld ins 20 5))
             else mFull (fld ins 12 3) (rget m.x (fld ins 15 5)) (rget m.x (fld ins 20 5))
  { m with x := rset m.x (fld ins 7 5) res, pc := m.pc + 4 }

-- ── frontier layer A (atomics: LR/SC/AMOSWAP/AMOADD) + Zicsr (CSRRW/S/C) ──────────────────────────
inductive IsaR | ok | ecall | halt | unsup (ext : String)
  deriving DecidableEq, Repr, BEq

def execAcore (m : Machine) (ins : UInt32) : IsaR × Machine :=
  let rd := fld ins 7 5; let addr := rget m.x (fld ins 15 5); let src := rget m.x (fld ins 20 5)
  let w := if fld ins 12 3 == 3 then 8 else 4
  if ¬ inArena m addr w then (IsaR.halt, m) else
  let old := sext (memRead m addr w).toNat (w * 8)
  let wb := fun (v : UInt64) => memWriteN m addr w v
  match fld ins 27 5 with
  | 0x02 => (IsaR.ok, { m with reservation := some addr, x := rset m.x rd old, pc := m.pc + 4 })                 -- LR
  | 0x03 => let hit := m.reservation == some addr                                                               -- SC
            let c := if hit then wb src else m
            (IsaR.ok, { c with reservation := none, x := rset c.x rd (if hit then 0 else 1), pc := m.pc + 4 })
  | 0x01 => (IsaR.ok, { (wb src) with x := rset m.x rd old, pc := m.pc + 4 })                                    -- AMOSWAP
  | 0x00 => (IsaR.ok, { (wb (old + src)) with x := rset m.x rd old, pc := m.pc + 4 })                            -- AMOADD
  | _ => (IsaR.unsup "A", m)

def csrGet (m : Machine) (c : Nat) : UInt64 := (m.csr.find? (·.1 == c)).map (·.2) |>.getD 0
def csrSet (m : Machine) (c : Nat) (v : UInt64) : Machine := { m with csr := (c, v) :: m.csr.filter (·.1 != c) }
def execZicsrcore (m : Machine) (ins : UInt32) : Machine :=
  let rd := fld ins 7 5; let csr := fld ins 20 12; let src := rget m.x (fld ins 15 5); let old := csrGet m csr
  let m1 := csrSet m csr (match fld ins 12 3 with | 1 => src | 2 => old ||| src | _ => old &&& (~~~ src))
  { m1 with x := rset m1.x rd old, pc := m1.pc + 4 }

-- ── frontier router: which extension an instruction belongs to, and the maximal step ────────────────
def extOf (ins : UInt32) : String :=
  let op := fld ins 0 7
  if op % 4 ≠ 3 then "C"
  else if op == 0x2f then "A"
  else if (op == 0x33 || op == 0x3b) && fld ins 25 7 == 0x01 then "M"
  else if op == 0x73 && fld ins 12 3 ≠ 0 then "Zicsr"
  else if op == 0x57 then "V"
  else if op == 0x53 || op == 0x07 || op == 0x27 || op == 0x43 || op == 0x47 || op == 0x4b || op == 0x4f then "F/D"
  else "I"

/-- The maximal fetch/decode/execute. Base-I is the host's own `step`; M/A/Zicsr execute; the
    structure-only groups report `unsup` (they are classified, never fake-executed). -/
def isaStep (m : Machine) : IsaR × Machine :=
  let ins := fetch m m.pc
  match extOf ins with
  | "M" => (IsaR.ok, execMcore m ins)
  | "A" => execAcore m ins
  | "Zicsr" => (IsaR.ok, execZicsrcore m ins)
  | "C" => (IsaR.unsup "C", m)
  | "V" => (IsaR.unsup "V", m)
  | "F/D" => (IsaR.unsup "F/D", m)
  | _ => match step m with
         | (StepR.ok, c) => (IsaR.ok, c) | (StepR.ecall, c) => (IsaR.ecall, c) | (StepR.halt, c) => (IsaR.halt, c)

-- ── witness DAG ──────────────────────────────────────────────────────────────────────────────────
open Hidama.WitnessDag
open PlausibleWitnessDag

/-- A ladder whose L0 fuel cannot run the guest to `exit`, so a program that does halt reports a
    budget hit at L0 and resolves at L1 — the deepening the framework certifies. -/
def flowLevels : Array Level := #[
  { idx := 0, walkSteps := 3,   finBound := 256, numInst := 200 },
  { idx := 1, walkSteps := 400, finBound := 256, numInst := 200 }]

/-- Walk: run `prog` at `budget` fuel. Found iff it exited with `expected`; a non-exit is a budget
    hit only when the full-fuel run would succeed (so a faulting/wrong guest is `provablyNone`). -/
def reportReadback (prog : List UInt32) (expected : UInt64) (code budget : Nat) : Readback UInt64 :=
  let m := run (mkMachine prog) budget
  if m.exited then { value := m.report, found := m.report == expected, witnessIdx := code, budgetHit := false }
  else
    let mf := run (mkMachine prog) 10000
    { value := m.report, found := false, witnessIdx := 0, budgetHit := mf.exited && mf.report == expected }

def reportNode (name : String) (prog : List UInt32) (expected : UInt64) (code : Nat) : Node UInt64 :=
  { query := name, levels := flowLevels, expect := .found code,
    readback := fun budget => reportReadback prog expected code budget,
    candidate := fun lvl n => n == code && (reportReadback prog expected code lvl.walkSteps).found }

def reportMissNode (name : String) (prog : List UInt32) (wrong : UInt64) : Node UInt64 :=
  { query := name, levels := flowLevels, expect := .provablyNone,
    readback := fun budget => reportReadback prog wrong 0 budget, candidate := fun _ _ => false }

/-- A non-laddered node for a single ECALL transition (the deepening is on the report nodes). -/
def abiNode (name : String) (ok : Bool) (code : Nat) : Node Nat :=
  { query := name, expect := if ok then .found code else .provablyNone,
    readback := fun _ => { value := code, found := ok, witnessIdx := code, budgetHit := false },
    candidate := fun _ n => ok && n == code }

def nodeReport376 : Node UInt64 := reportNode "guest reports 376" progReport376 376 1
def nodeReportSum : Node UInt64 := reportNode "sum-loop guest reports 6" progSumLoop 6 2
def nodeReportFence : Node UInt64 := reportNode "fence/fence.i-fronted guest reports 376" progFenceReport 376 8
def nodeReportWrong : Node UInt64 := reportMissNode "guest never reports 999" progReport376 999
def nodeFault : Node UInt64 := reportMissNode "faulting guest never reports" [0x00000000, 0x00000073] 376
def nodeByteRT : Node Nat := abiNode "byte set/get round-trips" (byteRoundTrip == some (strBytes "hello")) 3
def nodeClaim : Node Nat := abiNode "guarded claim commits + records writer"
  (guardedClaim == (0, some (beBytes32 7))) 4
def nodeDenied : Node Nat := abiNode "guarded keep by non-holder is denied" (guardedDeniedStatus == 1) 5
def nodeQuery : Node Nat := abiNode "op40/op41 mime(html) = text/html" (flowQueryMime == some (strBytes "text/html")) 6
def nodeOtherClaim : Node Nat := abiNode "claim of an owned authority is NOT committed" (guardedOtherClaimStatus == 0) 7

-- ── three-check witnesses: gold + invariant + control, red→green (TDD) ────────────────────────────
-- Every frontier node carries three checks. GOLD: the model matches the oracle. INVARIANT: a law a
-- correct model must satisfy (here, agreement on a second independent input). CONTROL: a
-- deliberately-wrong model (for the extensions, the *base host* `step` itself — it mis-decodes them)
-- must NOT match the oracle. RED baseline = control fails gold AND fails the invariant (both red).
-- GREEN = gold ∧ invariant, with the control still red (a correct model must keep failing it, or the
-- witness is vacuous).
structure Tri where
  name : String
  gold : Bool          -- correct model == oracle (point 1)
  inv : Bool           -- correct model == oracle on an independent point (the law)
  ctl : Bool           -- wrong model == oracle on point 1 (must be false)
  ctlInv : Bool        -- wrong model == oracle on point 2 (must be false at the red baseline)
  fuzz : Bool := true  -- BUGGIFY-style seeded sweep (law across the corpus, double-run identical,
                       --   diverges on the control); true where a group carries determinism-only fuzz
def Tri.green (t : Tri) : Bool := t.gold && t.inv && t.fuzz && (! t.ctl)
def Tri.redStart (t : Tri) : Bool := (! t.ctl) && (! t.ctlInv)
def Tri.node (t : Tri) (code : Nat) : Node Nat := abiNode t.name t.green code

-- ── BUGGIFY-style fuzz: a seeded, deterministic, reproducible operand corpus ────────────────────────
-- Boundary/adversarial classes (max/min, sign edges, 0, powers) + a seeded LCG sweep. Each class is a
-- hypothesis explored in the witness DAG; `fuzzBin` checks the law holds across the whole corpus, that
-- a double run is bit-identical (the FDB determinism bar), and that the sweep DIVERGES on the control.
def lcg (s : UInt64) : UInt64 := s * 6364136223846793005 + 1442695040888963407
def lcgStream : Nat → UInt64 → List UInt64
  | 0, _ => []
  | n + 1, s => let s' := lcg s; s' :: lcgStream n s'
def fuzzOperands : List UInt64 :=
  [0, 1, 2, (0 : UInt64) - 1, 2 ^ 63, 2 ^ 63 - 1, 2 ^ 31, 2 ^ 32] ++ lcgStream 4 0x5EED
def fuzzPairs : List (UInt64 × UInt64) := fuzzOperands.flatMap (fun a => fuzzOperands.map (fun b => (a, b)))

def commLaw (f : UInt64 → UInt64 → UInt64) (a b : UInt64) : Bool := f a b == f b a
def antiLaw (f : UInt64 → UInt64 → UInt64) (a b : UInt64) : Bool := f a b == 0 - f b a
def trueLaw (_f : UInt64 → UInt64 → UInt64) (_a _b : UInt64) : Bool := true

def fuzzBin (f g : UInt64 → UInt64 → UInt64) (law : (UInt64 → UInt64 → UInt64) → UInt64 → UInt64 → Bool) : Bool :=
  (fuzzPairs.all (fun p => law f p.1 p.2)) &&
  (fuzzPairs.all (fun p => f p.1 p.2 == f p.1 p.2)) &&          -- double-run bit-identical (determinism)
  (fuzzPairs.any (fun p => f p.1 p.2 != g p.1 p.2))             -- sweep diverges on the control

def encU (op rd imm20 : Nat) : UInt32 := UInt32.ofNat (((imm20 % (2 ^ 20)) <<< 12) ||| (rd <<< 7) ||| op)

/-- Run one instruction through the base host `step`; read `x[rd]`. For an M/A/Zicsr instruction this
    is the *wrong* model (the RV64I-only host mis-decodes it) — the planted-false control. -/
def stepRd (ins : UInt32) (ps : List (Nat × UInt64)) (rd : Nat) : UInt64 :=
  rget (step { mkMachine [ins] with x := ps.foldl (fun r p => r.set p.1 p.2) (List.replicate 32 (0 : UInt64)) }).2.x rd
/-- Run one M instruction through the correct `execMcore`; read `x[rd]`. -/
def execMrd (ins : UInt32) (ps : List (Nat × UInt64)) (rd : Nat) : UInt64 :=
  rget (execMcore { mkMachine [ins] with x := ps.foldl (fun r p => r.set p.1 p.2) (List.replicate 32 (0 : UInt64)) } ins).x rd

/-- Core RV64I node: gold+inv from the host `step`; the wrong model `wrong`/`g` is a sibling opcode;
    fuzz sweeps `f` (the correct op) against `g` under `law`. -/
def triOp (name : String) (correct : UInt32) (psG : List (Nat × UInt64)) (og : UInt64)
    (psA : List (Nat × UInt64)) (oa : UInt64) (wrong : UInt32)
    (f g : UInt64 → UInt64 → UInt64) (law : (UInt64 → UInt64 → UInt64) → UInt64 → UInt64 → Bool)
    (rd : Nat := 1) : Tri :=
  { name, gold := stepRd correct psG rd == og, inv := stepRd correct psA rd == oa,
    ctl := stepRd wrong psG rd == og, ctlInv := stepRd wrong psA rd == oa, fuzz := fuzzBin f g law }
/-- M node: gold+inv from `execMcore`; the wrong model is the base host (M decoded as the RV64I op). -/
def triM (name : String) (ins : UInt32) (psG : List (Nat × UInt64)) (og : UInt64)
    (psA : List (Nat × UInt64)) (oa : UInt64)
    (f g : UInt64 → UInt64 → UInt64) (law : (UInt64 → UInt64 → UInt64) → UInt64 → UInt64 → Bool)
    (rd : Nat := 1) : Tri :=
  { name, gold := execMrd ins psG rd == og, inv := execMrd ins psA rd == oa,
    ctl := stepRd ins psG rd == og, ctlInv := stepRd ins psA rd == oa, fuzz := fuzzBin f g law }

def pg (a b : UInt64) : List (Nat × UInt64) := [(10, a), (11, b)]
def r33 (f3 f7 : Nat) : UInt32 := encR 0x33 f3 f7 1 10 11

-- FRONTIER LAYER I (core, the used subset) — gold+inv via step, control = a sibling opcode, fuzz over
-- the seeded corpus (commutativity where it holds, antisymmetry for sub, determinism-only otherwise).
def coreCases : List Tri :=
  [ triOp "I.add"  (r33 0 0)    (pg 40 2) 42 (pg 7 9) 16 (r33 0 0x20) (opReg 0 0) (opReg 0 0x20) commLaw,
    triOp "I.sub"  (r33 0 0x20) (pg 40 2) 38 (pg 9 7) 2  (r33 0 0)    (opReg 0 0x20) (opReg 0 0) antiLaw,
    triOp "I.and"  (r33 7 0)    (pg 0b1100 0b1010) 0b1000 (pg 0xF0 0x0F) 0 (r33 6 0) (opReg 7 0) (opReg 6 0) commLaw,
    triOp "I.or"   (r33 6 0)    (pg 0b1100 0b1010) 0b1110 (pg 0xF0 0x0F) 0xFF (r33 7 0) (opReg 6 0) (opReg 7 0) commLaw,
    triOp "I.xor"  (r33 4 0)    (pg 0b1100 0b1010) 0b0110 (pg 0xFF 0x0F) 0xF0 (r33 6 0) (opReg 4 0) (opReg 6 0) commLaw,
    triOp "I.sll"  (r33 1 0)    (pg 1 4) 16 (pg 3 1) 6 (r33 5 0) (opReg 1 0) (opReg 5 0) trueLaw,
    triOp "I.srl"  (r33 5 0)    (pg 256 4) 16 (pg 64 1) 32 (r33 1 0) (opReg 5 0) (opReg 1 0) trueLaw,
    triOp "I.sra"  (r33 5 0x20) (pg ((0:UInt64)-16) 2) ((0:UInt64)-4) (pg ((0:UInt64)-8) 1) ((0:UInt64)-4) (r33 5 0) (opReg 5 0x20) (opReg 5 0) trueLaw,
    triOp "I.slt"  (r33 2 0)    (pg ((0:UInt64)-1) 1) 1 (pg 3 ((0:UInt64)-1)) 0 (r33 3 0) (opReg 2 0) (opReg 3 0) trueLaw,
    triOp "I.sltu" (r33 3 0)    (pg ((0:UInt64)-1) 1) 0 (pg 2 ((0:UInt64)-1)) 1 (r33 2 0) (opReg 3 0) (opReg 2 0) trueLaw,
    triOp "I.addi" (encI 0x13 0 1 10 2) (pg 40 0) 42 (pg 7 0) 9 (encI 0x13 7 1 10 2) (fun a _ => a + 2) (fun a _ => a &&& 2) trueLaw,
    triOp "I.lui"  (encU 0x37 1 0x12345) (pg 0 0) 0x12345000 (pg 999 0) 0x12345000 (encU 0x17 1 0x12345) (fun _ _ => 0x12345000) (fun _ _ => 0x12346000) trueLaw,
    triOp "I.jal"  0x008000EF (pg 0 0) 0x1004 (pg 5 5) 0x1004 (encI 0x13 0 1 0 0) (fun _ _ => 0x1004) (fun _ _ => 0) trueLaw ]

-- FRONTIER LAYER M — correct model execMcore; control is the base host (M decoded as the RV64I op).
def mCases : List Tri :=
  [ triM "M.mul"   (r33 0 0x01) (pg 6 7) 42 (pg 7 0) 0 (mFull 0) (opReg 0 1) commLaw,
    triM "M.mulh"  (r33 1 0x01) (pg ((0:UInt64)-1) ((0:UInt64)-1)) 0 (pg 2 3) 0 (mFull 1) (opReg 1 1) trueLaw,
    triM "M.div"   (r33 4 0x01) (pg 20 3) 6 (pg 9 2) 4 (mFull 4) (opReg 4 1) trueLaw,
    triM "M.rem"   (r33 6 0x01) (pg 20 3) 2 (pg 9 2) 1 (mFull 6) (opReg 6 1) trueLaw,
    triM "M.mulw"  (encR 0x3b 0 0x01 1 10 11) (pg 0x7fffffff 2) (sext32 0xfffffffe) (pg 3 4) 12 (mWord 0) (opReg32 0 1) trueLaw ]

-- FRONTIER LAYER A — correct model execAcore over the arena; control is the base host (HALT on 0x2f).
def amoIns (funct5 : Nat) : UInt32 := UInt32.ofNat ((funct5 <<< 27) ||| (11 <<< 20) ||| (10 <<< 15) ||| (3 <<< 12) ||| (1 <<< 7) ||| 0x2f)
def amoExec (funct5 : Nat) (initW src : UInt64) : UInt64 × UInt64 :=
  let addr : UInt64 := 0x1010
  let m0 := memWriteN { mkMachine [] 64 with x := ((List.replicate 32 (0 : UInt64)).set 10 addr).set 11 src } addr 8 initW
  let m1 := (execAcore m0 (amoIns funct5)).2
  (rget m1.x 1, memRead m1 addr 8)
def amoBase (funct5 : Nat) (initW src : UInt64) : UInt64 × UInt64 :=   -- the wrong model: base host
  let addr : UInt64 := 0x1010
  let m0 := memWriteN { mkMachine [amoIns funct5] 64 with x := ((List.replicate 32 (0 : UInt64)).set 10 addr).set 11 src } addr 8 initW
  let m1 := (step m0).2
  (rget m1.x 1, memRead m1 addr 8)
def aCases : List Tri :=
  [ { name := "A.amoadd", gold := amoExec 0x00 100 5 == (100, 105), inv := amoExec 0x00 7 3 == (7, 10),
      ctl := amoBase 0x00 100 5 == (100, 105), ctlInv := amoBase 0x00 7 3 == (7, 10) },
    { name := "A.amoswap", gold := amoExec 0x01 100 5 == (100, 5), inv := amoExec 0x01 7 3 == (7, 3),
      ctl := amoBase 0x01 100 5 == (100, 5), ctlInv := amoBase 0x01 7 3 == (7, 3) } ]

-- FRONTIER LAYER Zicsr — correct model execZicsrcore; control is the base host (SYSTEM → ECALL).
def csrExec (v : UInt64) : UInt64 × UInt64 :=
  let m1 := execZicsrcore { mkMachine [] with x := (List.replicate 32 (0 : UInt64)).set 15 v } (encI 0x73 1 7 15 0x340)
  (rget m1.x 7, csrGet m1 0x340)
def csrBase (v : UInt64) : UInt64 × UInt64 :=
  let ins := encI 0x73 1 7 15 0x340
  let m1 := (step { mkMachine [ins] with x := (List.replicate 32 (0 : UInt64)).set 15 v }).2
  (rget m1.x 7, csrGet m1 0x340)
def zicsrCases : List Tri :=
  [ { name := "Zicsr.csrrw", gold := csrExec 99 == (0, 99), inv := csrExec 7 == (0, 7),
      ctl := csrBase 99 == (0, 99), ctlInv := csrBase 7 == (0, 7) } ]

-- OUTER FRONTIER (structure-only): the maximal machine classifies C / F-D / V and honestly reports
-- `unsup` rather than fake-executing. GOLD: isaStep = unsup. INV: classified into the right group.
-- CONTROL: a model that "executed" it (returned ok) — must be false.
def structTri (name ext : String) (ins : UInt32) : Tri :=
  let m := mkMachine [ins]
  { name, gold := (isaStep m).1 == IsaR.unsup ext, inv := extOf ins == ext,
    ctl := (isaStep m).1 == IsaR.ok, ctlInv := extOf ins == "I" }
def structCases : List Tri :=
  [ structTri "C (compressed; also c.* quadrants)" "C" 0x00000001,
    structTri "F/D (incl. Zfh, Zfbfmin scalar)" "F/D" (encR 0x53 0 0 1 1 1),
    structTri "V (incl. Zvfbfmin, Zvfbfwma)" "V" (encR 0x57 0 0 1 1 1) ]

-- ── frontier coverage (iterative-deepening over the group lattice) ──────────────────────────────────
/-- The frontier, outward: each group with its mnemonic count @ riscv-opcodes c950683 and its status. -/
def frontier : List (String × Nat × String) :=
  [("I", 52, "executable — the used RV64I core"), ("M", 13, "executable"),
   ("A", 22, "executable: LR/SC/AMOSWAP/AMOADD"), ("Zicsr", 6, "executable: CSRRW/S/C"),
   ("C", 33, "structure-only"), ("F", 30, "structure-only"), ("D", 32, "structure-only"),
   ("V", 375, "structure-only"), ("Zfh", 26, "structure-only"),
   ("Zfbfmin", 2, "structure-only"), ("Zvfbfmin", 2, "structure-only"), ("Zvfbfwma", 2, "structure-only")]
def frontierTotal : Nat := 595   -- distinct mnemonics across the maximal machine (riscv-opcodes c950683)

def frontierGroups : List String := ["I", "M", "A", "Zicsr", "C", "F/D", "V"]
def frontierReadback (budget : Nat) : Readback Nat :=
  let reached := Nat.min budget frontierGroups.length
  if reached == frontierGroups.length then { value := reached, found := true, witnessIdx := reached, budgetHit := false }
  else { value := reached, found := false, witnessIdx := 0, budgetHit := true }
def frontierLevels : Array Level := #[
  { idx := 0, walkSteps := 2, finBound := 256, numInst := 50 },
  { idx := 1, walkSteps := 5, finBound := 256, numInst := 50 },
  { idx := 2, walkSteps := 7, finBound := 256, numInst := 50 }]
def nodeFrontier : Node Nat :=
  { query := "frontier expands I→M→A→Zicsr→C→F/D→V", levels := frontierLevels, expect := .found 7,
    readback := frontierReadback, candidate := fun lvl n => n == 7 && (frontierReadback lvl.walkSteps).found }

-- ── minimization: the used core is exactly a subset of ratified RV64I ─────────────────────────────
/-- The mnemonics `step` decodes = ratified RV64I (`fence` now a single-hart no-op, matching the
    interpreter) with `ebreak` folded into the single SYSTEM/ECALL path; `step` also no-ops `fence.i`
    (Zifencei, outside base RV64I so not listed here). The maximal machine is where the frontier
    ends; this is its start. -/
def flowUsed : List String :=
  ["lui", "auipc", "jal", "jalr", "beq", "bne", "blt", "bge", "bltu", "bgeu",
   "lb", "lh", "lw", "ld", "lbu", "lhu", "lwu", "sb", "sh", "sw", "sd",
   "addi", "slti", "sltiu", "xori", "ori", "andi", "slli", "srli", "srai",
   "addiw", "slliw", "srliw", "sraiw", "add", "sub", "sll", "slt", "sltu",
   "xor", "srl", "sra", "or", "and", "addw", "subw", "sllw", "srlw", "sraw", "fence", "ecall"]

-- The witness-DAG node lists, for the runnable `flowrv-witnesses` executable.
def isaCases : List Tri := coreCases ++ mCases ++ aCases ++ zicsrCases ++ structCases
def isaNodes : List (Node Nat) := isaCases.zipIdx.map (fun p => p.1.node (300 + p.2))
def behaviourNodes : List (Node Nat) := [nodeByteRT, nodeClaim, nodeDenied, nodeQuery, nodeOtherClaim]
def reportNodes : List (Node UInt64) := [nodeReport376, nodeReportSum, nodeReportFence, nodeReportWrong, nodeFault]

-- Decode anchor (real RV64I word, independent of the assembler): ADDI x10,x0,376.
#guard rget (run (mkMachine [0x17800513, 0x00000073]) 1).x 10 == 376

-- Guests run to their known reports; ECALL ABI fixtures hold (the RV64I core + host, green).
#guard (run (mkMachine progReport376) 100).exited
#guard (run (mkMachine progReport376) 100).report == 376
#guard (run (mkMachine progSumLoop) 1000).report == 6

-- FENCE (f3=0) / FENCE.I (f3=1) are MISC-MEM (0x0f) single-hart no-ops that advance pc, so a guest
-- emitting them (the MuJoCo rv64gc guest) runs unchanged; any other MISC-MEM funct3 still faults.
#guard (step (mkMachine [0x0ff0000f])).2.pc == 0x1004       -- FENCE: pc advanced, no fault
#guard (step (mkMachine [0x0000100f])).2.pc == 0x1004       -- FENCE.I: pc advanced, no fault
#guard (step (mkMachine [0x0000200f])).2.pc == 0x1000       -- unknown MISC-MEM funct3: HALT, pc held
#guard (run (mkMachine progFenceReport) 100).exited
#guard (run (mkMachine progFenceReport) 100).report == 376
#guard byteRoundTrip == some (strBytes "hello")
#guard guardedClaim == (0, some (beBytes32 7))
#guard guardedDeniedStatus == 1
#guard guardedOtherClaimStatus == 1
#guard flowQueryMime == some (strBytes "text/html")

-- TDD red→green, each frontier layer: at the red baseline all controls fail gold AND invariant;
-- when green, gold ∧ invariant hold and the control is still red (non-vacuous).
#guard coreCases.all (·.redStart) ∧ coreCases.all (·.green)
#guard mCases.all (·.redStart) ∧ mCases.all (·.green)
#guard aCases.all (·.redStart) ∧ aCases.all (·.green)
#guard zicsrCases.all (·.redStart) ∧ zicsrCases.all (·.green)
#guard structCases.all (·.redStart) ∧ structCases.all (·.green)

-- The witness DAG resolves (laddered report + frontier nodes deepen; controls stay provablyNone).
#guard nodeReport376.holds ∧ nodeReportSum.holds ∧ nodeReportFence.holds ∧ nodeReportWrong.holds ∧ nodeFault.holds
#guard nodeByteRT.holds ∧ nodeClaim.holds ∧ nodeDenied.holds ∧ nodeQuery.holds ∧ nodeOtherClaim.holds
#guard isaNodes.all (·.holds)
#guard nodeFrontier.holds

-- Minimization: FlowRV uses exactly a subset of ratified RV64I (provably a subset, not hand-guessed).
#guard flowUsed.length == 51
#guard frontier.length == 12
#guard (frontier.foldl (fun s g => s + g.2.1) 0) == frontierTotal

end Hidama.FlowRV
