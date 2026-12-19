/-
 * GuestRV.lean
 *
 * This source file is part of the FoundationDB open source project
 *
 * Copyright 2013-2026 Apple Inc. and the FoundationDB project authors
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
-/
import TrustLean.MicroC.UnsignedEval
import TrustLean.MicroC.PrettyPrint
import Std.Data.HashMap

/-!
# GuestRV: the rv64i interpreter written in Trust-Lean MicroC

One source for every machine that runs RISC-V content: the step below is printed to C (a CPU, or an `rv64imac`
ELF) and to Slang (SPIR-V on a GPU, one hart per invocation). Its meaning is Trust-Lean's `evalMicroC_uint64`,
so a register is a 64-bit value that wraps and a shift of 64 or more is an evaluation error.

The judge is the RISC-V specification, through sail-riscv: a hart is a user-mode rv64i hart with Zifencei, its memory
the one window below, misaligned data accesses allowed. Every reserved encoding raises illegal-instruction. A trap
leaves the state as it was, pc on the instruction, and records the cause (mcause); an ECALL stops with status 1 for
the host to serve, every other trap with status 2. M, A, C, F, D and Zicsr are not yet implemented, so their
encodings are illegal instructions, as they are on an rv64i hart. GuestRV replaces FlowRV (fdbserver/netphys/FlowRV.h),
which is checked against the same cases but is not the reference.

Guest memory is an array of 32-bit words, `mem[memBase + offset / 4]`, for guest addresses
`[guestBase, guestBase + memBytes)`. Accesses may be misaligned; aligned words take one load or store.
-/
namespace GuestRV
open TrustLean

def var (name : String) : MicroCExpr := .varRef name
def literal (n : Nat) : MicroCExpr := .litInt n
def plus (a b : MicroCExpr) : MicroCExpr := .binOp .add a b
def minus (a b : MicroCExpr) : MicroCExpr := .binOp .sub a b
def times (a b : MicroCExpr) : MicroCExpr := .binOp .mul a b
def bitAnd (a b : MicroCExpr) : MicroCExpr := .binOp .band a b
def bitOr (a b : MicroCExpr) : MicroCExpr := .binOp .bor a b
def bitXor (a b : MicroCExpr) : MicroCExpr := .binOp .bxor a b
def shiftLeft (a b : MicroCExpr) : MicroCExpr := .binOp .bshl a b
def shiftRight (a b : MicroCExpr) : MicroCExpr := .binOp .bshr a b
def equal (a b : MicroCExpr) : MicroCExpr := .binOp .eqOp a b
def less (a b : MicroCExpr) : MicroCExpr := .binOp .ltOp a b
def both (a b : MicroCExpr) : MicroCExpr := .binOp .land a b
def negate (a : MicroCExpr) : MicroCExpr := .unaryOp .lnot a
def assign (name : String) (value : MicroCExpr) : MicroCStmt := .assign name value
def whenTrue (condition : MicroCExpr) (body : MicroCStmt) : MicroCStmt := .ite condition body .skip

def seqs : List MicroCStmt → MicroCStmt
  | [] => .skip
  | [s] => s
  | s :: rest => .seq s (seqs rest)

/-- An if-chain on `scrutinee == value`; MicroC has no switch. -/
def switchOn (scrutinee : MicroCExpr) (arms : List (Nat × MicroCStmt)) (otherwise : MicroCStmt) : MicroCStmt :=
  arms.foldr (fun (value, body) rest => .ite (equal scrutinee (literal value)) body rest) otherwise

def allOnes : Nat := 2 ^ 64 - 1
def signBit : Nat := 2 ^ 63

def lowBits (e : MicroCExpr) (bits : Nat) : MicroCExpr := bitAnd e (literal (2 ^ bits - 1))
def field (shift bits : Nat) : MicroCExpr := lowBits (shiftRight (var "ins") (literal shift)) bits
/-- The low `bits` of `e`, sign-extended to 64: `(v ^ s) - s` with `s` the field's sign bit. -/
def signExtend (e : MicroCExpr) (bits : Nat) : MicroCExpr :=
  minus (bitXor (lowBits e bits) (literal (2 ^ (bits - 1)))) (literal (2 ^ (bits - 1)))
def lessSigned (a b : MicroCExpr) : MicroCExpr :=
  less (bitXor a (literal signBit)) (bitXor b (literal signBit))
/-- Arithmetic right shift by `amount` in `[0, 64)`: the logical shift, then the vacated bits filled from the sign. -/
def shiftRightArithmetic (a amount : MicroCExpr) : MicroCExpr :=
  bitOr (shiftRight a amount)
    (bitAnd (minus (literal 0) (shiftRight a (literal 63)))
      (bitXor (literal allOnes) (shiftRight (literal allOnes) amount)))

def register (index : MicroCExpr) : MicroCExpr := .arrayAccess (var "x") index
def wordIndex (offset : MicroCExpr) : MicroCExpr := plus (var "memBase") (shiftRight offset (literal 2))
def memoryWord (index : MicroCExpr) : MicroCExpr := .arrayAccess (var "mem") index
def byteShift (offset : MicroCExpr) : MicroCExpr := times (bitAnd offset (literal 3)) (literal 8)
def byteAt (offset : MicroCExpr) : MicroCExpr :=
  bitAnd (shiftRight (memoryWord (wordIndex offset)) (byteShift offset)) (literal 255)
def offsetPlus (n : Nat) : MicroCExpr := if n == 0 then var "offset" else plus (var "offset") (literal n)
def bytesAt (count : Nat) : MicroCExpr :=
  (List.range count).foldl (fun acc n =>
    if n == 0 then byteAt (offsetPlus 0) else bitOr acc (shiftLeft (byteAt (offsetPlus n)) (literal (8 * n))))
    (literal 0)
def aligned4 : MicroCExpr := equal (bitAnd (var "offset") (literal 3)) (literal 0)

/-- `value` = the `width` bytes at `offset`, little-endian. -/
def loadValue (width : Nat) : MicroCStmt :=
  match width with
  | 4 => .ite aligned4 (assign "value" (memoryWord (wordIndex (var "offset")))) (assign "value" (bytesAt 4))
  | 8 => .ite aligned4
      (assign "value" (bitOr (memoryWord (wordIndex (var "offset")))
        (shiftLeft (memoryWord (wordIndex (offsetPlus 4))) (literal 32))))
      (assign "value" (bytesAt 8))
  | n => assign "value" (bytesAt n)

def storeByte (offset value : MicroCExpr) : MicroCStmt :=
  .store (var "mem") (wordIndex offset)
    (bitOr (bitAnd (memoryWord (wordIndex offset)) (bitXor (literal 0xffffffff) (shiftLeft (literal 255) (byteShift offset))))
      (shiftLeft (bitAnd value (literal 255)) (byteShift offset)))

/-- The low `width` bytes of `b` to `offset`. -/
def storeValue (width : Nat) : MicroCStmt :=
  let bytes := seqs ((List.range width).map fun n =>
    storeByte (offsetPlus n) (if n == 0 then var "b" else shiftRight (var "b") (literal (8 * n))))
  match width with
  | 4 => .ite aligned4 (.store (var "mem") (wordIndex (var "offset")) (lowBits (var "b") 32)) bytes
  | 8 => .ite aligned4
      (seqs [.store (var "mem") (wordIndex (var "offset")) (lowBits (var "b") 32),
             .store (var "mem") (wordIndex (offsetPlus 4)) (shiftRight (var "b") (literal 32))])
      bytes
  | _ => bytes

/-- FlowRV's `inArena`: `address >= guestBase && (address - guestBase) + width <= memBytes`. -/
def inArena (address : MicroCExpr) (width : Nat) : MicroCExpr :=
  both (negate (less address (var "guestBase")))
    (less (plus (minus address (var "guestBase")) (literal width)) (plus (var "memBytes") (literal 1)))

/-- A trap: the instruction does not retire, and `cause` is its mcause as a user-mode hart would raise it. ECALL
stops with status 1, for the host to serve; every other trap stops with status 2. -/
def trap (cause : Nat) : MicroCStmt :=
  seqs [assign "status" (literal (if cause == 8 then 1 else 2)), assign "cause" (literal cause)]
def misalignedTarget : Nat := 0
def fetchAccessFault : Nat := 1
def illegalInstruction : Nat := 2
def breakpoint : Nat := 3
def loadAccessFault : Nat := 5
def storeAccessFault : Nat := 7
def environmentCall : Nat := 8
def illegal : MicroCStmt := trap illegalInstruction

def write (value : MicroCExpr) : MicroCStmt := seqs [assign "result" value, assign "writes" (literal 1)]
def writeBool (condition : MicroCExpr) : MicroCStmt := .ite condition (write (literal 1)) (write (literal 0))
def signExtend32 (e : MicroCExpr) : MicroCExpr := signExtend e 32

def a : MicroCExpr := var "a"
def b : MicroCExpr := var "b"
def immediateI : MicroCExpr := var "immI"
def shamt64 (amount : MicroCExpr) : MicroCExpr := bitAnd amount (literal 63)
def shamt32 (amount : MicroCExpr) : MicroCExpr := bitAnd amount (literal 31)
def isZero (e : MicroCExpr) : MicroCExpr := equal e (literal 0)
def either (p q : MicroCExpr) : MicroCExpr := .binOp .lor p q

/-- Control transfer with IALIGN = 32: a target that is not 4-byte aligned traps on the jump, which then writes
nothing. It becomes 16 with the C extension. -/
def jumpTo (target : MicroCExpr) : MicroCStmt :=
  seqs [assign "next" target, whenTrue (negate (isZero (bitAnd (var "next") (literal 3)))) (trap misalignedTarget)]

def memoryAccess (address : MicroCExpr) (width cause : Nat) (body : MicroCStmt) : MicroCStmt :=
  .ite (inArena address width) (seqs [assign "offset" (minus address (var "guestBase")), body]) (trap cause)

def loadInstruction : MicroCStmt :=
  let address := plus a immediateI
  let arm (width : Nat) := memoryAccess address width loadAccessFault (seqs [loadValue width,
    .ite (less (var "f3") (literal 4))
      (write (if width == 8 then var "value" else signExtend (var "value") (8 * width)))
      (write (var "value"))])
  switchOn (var "f3") [(0, arm 1), (1, arm 2), (2, arm 4), (3, arm 8), (4, arm 1), (5, arm 2), (6, arm 4)] illegal

def storeInstruction : MicroCStmt :=
  let address := plus a (var "immS")
  let arm (width : Nat) := memoryAccess address width storeAccessFault (storeValue width)
  switchOn (var "f3") [(0, arm 1), (1, arm 2), (2, arm 4), (3, arm 8)] illegal

def branchInstruction : MicroCStmt :=
  let on (condition : MicroCExpr) := whenTrue condition (jumpTo (plus (var "pc") (var "immB")))
  switchOn (var "f3") [
    (0, on (equal a b)), (1, on (negate (equal a b))),
    (4, on (lessSigned a b)), (5, on (negate (lessSigned a b))),
    (6, on (less a b)), (7, on (negate (less a b)))] illegal

/-- `ins[31:from]`, the bits above a shift amount, which select the shift and must otherwise be zero. -/
def upperBits (from_ : Nat) : MicroCExpr := shiftRight (var "ins") (literal from_)

def immediateArithmetic : MicroCStmt :=
  switchOn (var "f3") [
    (0, write (plus a immediateI)),
    (1, .ite (isZero (upperBits 26)) (write (shiftLeft a (shamt64 immediateI))) illegal),
    (2, writeBool (lessSigned a immediateI)),
    (3, writeBool (less a immediateI)),
    (4, write (bitXor a immediateI)),
    (5, .ite (isZero (upperBits 26)) (write (shiftRight a (shamt64 immediateI)))
      (.ite (equal (upperBits 26) (literal 0x10)) (write (shiftRightArithmetic a (shamt64 immediateI))) illegal)),
    (6, write (bitOr a immediateI))]
    (write (bitAnd a immediateI))

def immediateArithmeticWord : MicroCStmt :=
  switchOn (var "f3") [
    (0, write (signExtend32 (plus a immediateI))),
    (1, .ite (isZero (upperBits 25)) (write (signExtend32 (shiftLeft a (shamt32 immediateI)))) illegal),
    (5, .ite (isZero (upperBits 25)) (write (signExtend32 (shiftRight (lowBits a 32) (shamt32 immediateI))))
      (.ite (equal (upperBits 25) (literal 0x20))
        (write (signExtend32 (shiftRightArithmetic (signExtend32 a) (shamt32 immediateI)))) illegal))]
    illegal

def registerArithmetic : MicroCStmt :=
  .ite (isZero (var "f7"))
    (switchOn (var "f3") [
      (0, write (plus a b)),
      (1, write (shiftLeft a (shamt64 b))),
      (2, writeBool (lessSigned a b)),
      (3, writeBool (less a b)),
      (4, write (bitXor a b)),
      (5, write (shiftRight a (shamt64 b))),
      (6, write (bitOr a b))]
      (write (bitAnd a b)))
    (.ite (equal (var "f7") (literal 0x20))
      (switchOn (var "f3") [(0, write (minus a b)), (5, write (shiftRightArithmetic a (shamt64 b)))] illegal)
      illegal)

def registerArithmeticWord : MicroCStmt :=
  .ite (isZero (var "f7"))
    (switchOn (var "f3") [
      (0, write (signExtend32 (plus a b))),
      (1, write (signExtend32 (shiftLeft a (shamt32 b)))),
      (5, write (signExtend32 (shiftRight (lowBits a 32) (shamt32 b))))] illegal)
    (.ite (equal (var "f7") (literal 0x20))
      (switchOn (var "f3") [
        (0, write (signExtend32 (minus a b))),
        (5, write (signExtend32 (shiftRightArithmetic (signExtend32 a) (shamt32 b))))] illegal)
      illegal)

def decodeFields : MicroCStmt := seqs [
  assign "op" (lowBits (var "ins") 7),
  assign "rd" (field 7 5),
  assign "f3" (field 12 3),
  assign "rs1" (field 15 5),
  assign "rs2" (field 20 5),
  assign "f7" (field 25 7),
  assign "a" (register (var "rs1")),
  assign "b" (register (var "rs2")),
  assign "immI" (signExtend (shiftRight (var "ins") (literal 20)) 12),
  assign "immS" (signExtend (bitOr (shiftLeft (field 25 7) (literal 5)) (field 7 5)) 12),
  assign "immB" (signExtend (bitOr (bitOr (shiftLeft (field 31 1) (literal 12)) (shiftLeft (field 7 1) (literal 11)))
    (bitOr (shiftLeft (field 25 6) (literal 5)) (shiftLeft (field 8 4) (literal 1)))) 13),
  assign "immU" (signExtend (bitAnd (var "ins") (literal 0xfffff000)) 32),
  assign "immJ" (signExtend (bitOr (bitOr (shiftLeft (field 31 1) (literal 20)) (bitAnd (var "ins") (literal 0xff000)))
    (bitOr (shiftLeft (field 20 1) (literal 11)) (shiftLeft (field 21 10) (literal 1)))) 21),
  assign "next" (plus (var "pc") (literal 4)),
  assign "writes" (literal 0)]

def execute : MicroCStmt :=
  switchOn (var "op") [
    (0x37, write (var "immU")),
    (0x17, write (plus (var "pc") (var "immU"))),
    (0x6f, seqs [write (plus (var "pc") (literal 4)), jumpTo (plus (var "pc") (var "immJ"))]),
    (0x67, .ite (isZero (var "f3"))
      (seqs [write (plus (var "pc") (literal 4)),
        jumpTo (bitAnd (plus a immediateI) (literal (allOnes - 1)))])
      illegal),
    (0x63, branchInstruction),
    (0x03, loadInstruction),
    (0x23, storeInstruction),
    (0x13, immediateArithmetic),
    (0x1b, immediateArithmeticWord),
    (0x33, registerArithmetic),
    (0x3b, registerArithmeticWord),
    -- FENCE ignores its fm, pred, succ, rs1 and rd (reserved values are ordinary fences); FENCE.I (Zifencei)
    -- ignores imm, rs1 and rd. A hart re-fetches every instruction, so neither has more to do.
    (0x0f, .ite (less (var "f3") (literal 2)) .skip illegal),
    (0x73, .ite (equal (var "ins") (literal 0x00000073)) (trap environmentCall)
      (.ite (equal (var "ins") (literal 0x00100073)) (trap breakpoint) illegal))]
    illegal

/-- One instruction of a user-mode rv64i hart. -/
def step : MicroCStmt := seqs [
  .ite (inArena (var "pc") 4)
    (seqs [assign "offset" (minus (var "pc") (var "guestBase")), loadValue 4, assign "ins" (var "value"),
      .ite (equal (bitAnd (var "ins") (literal 3)) (literal 3)) (seqs [decodeFields, execute]) illegal])
    (trap fetchAccessFault),
  whenTrue (equal (var "status") (literal 0)) (seqs [
    whenTrue (equal (var "writes") (literal 1)) (.store (var "x") (var "rd") (var "result")),
    .store (var "x") (literal 0) (literal 0),
    assign "pc" (var "next"),
    assign "count" (plus (var "count") (literal 1))])]

def runCondition : MicroCExpr := both (equal (var "status") (literal 0)) (less (var "count") (var "budget"))
def run : MicroCStmt := .while_ runCondition step

/-! ## The hart record, shared by the Lean harness, the C print and the Slang print -/

/-- 64-bit words per hart in the `state` buffer: x0..x31, then these. -/
def stateWords : Nat := 64
def stateFields : List (String × Nat) :=
  [("pc", 32), ("status", 33), ("count", 34), ("budget", 35), ("guestBase", 36), ("memBytes", 37), ("memBase", 38),
   ("cause", 39)]

/-! ## Printers -/

structure Target where
  /-- `true` prints Slang, `false` prints C. -/
  slang : Bool
  /-- A planted printer defect for the reverse control: arithmetic right shifts printed as logical ones. -/
  breakShiftRightArithmetic : Bool := false

partial def printExpression (target : Target) : MicroCExpr → String
  | .litInt n => s!"{n}ull"
  | .litU32 n => s!"{n.toNat}ull"
  | .litBool value => if value then "true" else "false"
  | .varRef name => name
  | .binOp op left right =>
    "(" ++ printExpression target left ++ " " ++ microCBinOpToString op ++ " " ++ printExpression target right ++ ")"
  | .unaryOp .lnot e => "(!" ++ printExpression target e ++ ")"
  | .unaryOp _ e => printExpression target e
  | .powCall base _ => printExpression target base
  | .arrayAccess (.varRef "mem") index =>
    if target.slang then s!"uint64_t(mem[uint({printExpression target index})])"
    else s!"((uint64_t)mem[{printExpression target index}])"
  | .arrayAccess base index =>
    if target.slang then s!"{printExpression target base}[uint({printExpression target index})]"
    else s!"{printExpression target base}[{printExpression target index}]"

partial def printStatement (target : Target) : MicroCStmt → String
  | .assign name e => s!"{name} = {printExpression target e};"
  | .store (.varRef "mem") index value =>
    if target.slang then s!"mem[uint({printExpression target index})] = uint({printExpression target value});"
    else s!"mem[{printExpression target index}] = (uint32_t)({printExpression target value});"
  | .store base index value =>
    let indexText := if target.slang then s!"uint({printExpression target index})" else printExpression target index
    s!"{printExpression target base}[{indexText}] = {printExpression target value};"
  | .load name base index => s!"{name} = {printExpression target (.arrayAccess base index)};"
  | .seq first second => printStatement target first ++ "\n" ++ printStatement target second
  | .ite condition thenBranch elseBranch =>
    match elseBranch with
    | .skip => s!"if ({printExpression target condition}) \{\n{printStatement target thenBranch}\n}"
    | _ => s!"if ({printExpression target condition}) \{\n{printStatement target thenBranch}\n} else \{\n" ++
        s!"{printStatement target elseBranch}\n}"
  | .while_ condition body => s!"while ({printExpression target condition}) \{\n{printStatement target body}\n}"
  | .skip => ";"
  | .break_ => "break;"
  | .continue_ => "continue;"
  | .return_ _ => "#error return"
  | .call _ _ _ => "#error call"

/-- Every scalar the run assigns, in first-assignment order. -/
partial def assignedNames : MicroCStmt → List String
  | .assign name _ => [name]
  | .load name _ _ => [name]
  | .seq first second => assignedNames first ++ assignedNames second
  | .ite _ first second => assignedNames first ++ assignedNames second
  | .while_ _ body => assignedNames body
  | _ => []

/-- The planted defect swaps every arithmetic right shift for a logical one; `shiftRightArithmetic` is the only
place the 63-bit sign probe `x >> 63` appears, so the mutation replaces that subexpression with zero. -/
partial def breakShifts : MicroCExpr → MicroCExpr
  | .binOp .bshr _ (.litInt 63) => literal 0
  | .binOp op left right => .binOp op (breakShifts left) (breakShifts right)
  | .unaryOp op e => .unaryOp op (breakShifts e)
  | .arrayAccess base index => .arrayAccess (breakShifts base) (breakShifts index)
  | e => e

partial def breakShiftsStatement : MicroCStmt → MicroCStmt
  | .assign name e => .assign name (breakShifts e)
  | .store base index value => .store base (breakShifts index) (breakShifts value)
  | .seq first second => .seq (breakShiftsStatement first) (breakShiftsStatement second)
  | .ite condition first second => .ite condition (breakShiftsStatement first) (breakShiftsStatement second)
  | .while_ condition body => .while_ condition (breakShiftsStatement body)
  | s => s

def printedRun (target : Target) : MicroCStmt :=
  if target.breakShiftRightArithmetic then breakShiftsStatement run else run

def localNames : List String :=
  ((assignedNames run).eraseDups.filter fun name => !(stateFields.map (·.1)).contains name)

def generatedHeader : String :=
  "Generated by guestrv_emit from Trust-Lean MicroC (V-Sekai-fire/trust-lean 39a6c26). Do not edit."

/-- The body shared by both prints: copy one hart in, run, copy it out. `hart` and `state` are bound by the caller. -/
def hartBody (target : Target) : String := Id.run do
  let mut out := "uint64_t x[32];\n"
  out := out ++ s!"for (uint r = 0; r < 32; r++) \{ x[r] = state[hart * {stateWords} + r]; }\n"
  for (name, index) in stateFields do
    out := out ++ s!"uint64_t {name} = state[hart * {stateWords} + {index}];\n"
  for name in localNames do
    out := out ++ s!"uint64_t {name} = 0ull;\n"
  out := out ++ printStatement target (printedRun target) ++ "\n"
  out := out ++ s!"for (uint r = 0; r < 32; r++) \{ state[hart * {stateWords} + r] = x[r]; }\n"
  for (name, index) in stateFields do
    out := out ++ s!"state[hart * {stateWords} + {index}] = {name};\n"
  return out

def printSlang (target : Target := { slang := true }) : String :=
  s!"// {generatedHeader}\n" ++
  "[[vk::binding(0, 0)]] RWStructuredBuffer<uint64_t> state;\n" ++
  "[[vk::binding(1, 0)]] RWStructuredBuffer<uint> mem;\n" ++
  "[[vk::push_constant]] cbuffer Dispatch { uint hartCount; };\n" ++
  "[shader(\"compute\")]\n[numthreads(64, 1, 1)]\n" ++
  "void main(uint3 dispatchThread : SV_DispatchThreadID) {\n" ++
  "uint hart = dispatchThread.x;\nif (hart >= hartCount) { return; }\n" ++
  hartBody { target with slang := true } ++ "}\n"

def printC (target : Target := { slang := false }) : String :=
  s!"/* {generatedHeader} */\n" ++
  "static void guestrv_hart(uint64_t *restrict state, uint32_t *restrict mem, uint32_t hart) {\n" ++
  "typedef uint32_t uint;\n" ++
  hartBody { target with slang := false } ++ "}\n"

end GuestRV
