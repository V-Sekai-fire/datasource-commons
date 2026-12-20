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

The judge is the RISC-V specification, through sail-riscv: a hart is a user-mode rv64i hart with Zifencei and part of
Zve64x (VLEN 128, ELEN 64; see `CHANGELOG.md` for which instructions), its memory the one window below, misaligned
scalar data accesses allowed. Every reserved encoding raises illegal-instruction. A trap leaves the state as it was,
pc on the instruction, and records the cause (mcause); an ECALL stops with status 1 for the host to serve, every
other trap with status 2. M, A, C, F, D and the rest of Zve64x are not yet implemented, so their encodings are
illegal instructions here, which for the rest of Zve64x the judge does not accept. Zicsr reaches the vector CSRs only. GuestRV replaces FlowRV (fdbserver/netphys/FlowRV.h),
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

/-- A store that starts in the window and runs past its end writes the bytes below the end before it faults. sail
splits a misaligned access into naturally aligned pieces, lowest address first, and checks each piece alone; the
window's end is 8-byte aligned, so every piece below it is written. One that starts below the window faults on its
first piece and writes nothing. -/
def storeBelowEnd (address : MicroCExpr) (width : Nat) : MicroCStmt :=
  whenTrue (both (negate (less address (var "guestBase"))) (less (minus address (var "guestBase")) (var "memBytes")))
    (seqs ([assign "offset" (minus address (var "guestBase"))] ++ (List.range width).map fun n =>
      whenTrue (less (offsetPlus n) (var "memBytes"))
        (storeByte (offsetPlus n) (if n == 0 then var "b" else shiftRight (var "b") (literal (8 * n))))))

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
  let arm (width : Nat) := .ite (inArena address width)
    (seqs [assign "offset" (minus address (var "guestBase")), storeValue width])
    (seqs [storeBelowEnd address width, trap storeAccessFault])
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

/-! ## Zve64x: VLEN 128, ELEN 64

The vector register file is `v`, 64 words of 64 bits, register r in words 2r and 2r + 1. An element of SEW bits sits
at bit `i * SEW` of its register group, whose registers are consecutive. Tail and inactive elements stay undisturbed,
which both agnostic policies allow. -/

/-- Planted defects for the frontier's calibration: each breaks one level and must be found 8 of 8. -/
inductive Defect where
  | none
  | vlOffByOne
  | maskIgnored
  | swappedSubtract
  | shiftRightKindsSwapped
  | unsignedLessThan
  | reductionWithoutScalar
  | strideIgnored
  | remainderSignFromDivisor
  | signedWideningZeroExtends
  | roundingModeIgnored
  | carryInIgnored
  | iotaInclusive
  deriving BEq, Repr, Inhabited

def Defect.name : Defect → String
  | .none => "none"
  | .vlOffByOne => "vl_off_by_one"
  | .maskIgnored => "mask_ignored"
  | .swappedSubtract => "swapped_subtract"
  | .shiftRightKindsSwapped => "shift_right_kinds_swapped"
  | .unsignedLessThan => "unsigned_less_than"
  | .reductionWithoutScalar => "reduction_without_scalar"
  | .strideIgnored => "stride_ignored"
  | .remainderSignFromDivisor => "remainder_sign_from_divisor"
  | .signedWideningZeroExtends => "signed_widening_zero_extends"
  | .roundingModeIgnored => "rounding_mode_ignored"
  | .carryInIgnored => "carry_in_ignored"
  | .iotaInclusive => "iota_inclusive"

def allDefects : List Defect :=
  [.vlOffByOne, .maskIgnored, .swappedSubtract, .shiftRightKindsSwapped, .unsignedLessThan, .reductionWithoutScalar,
    .strideIgnored, .remainderSignFromDivisor, .signedWideningZeroExtends,
    .roundingModeIgnored, .carryInIgnored, .iotaInclusive]

def vectorRegisterBytes : Nat := 16

def vectorWord (register element width : MicroCExpr) : MicroCExpr :=
  -- The `& 63` never binds for a legal access (an aligned group ends by v31); it keeps a planted defect in bounds.
  bitAnd (plus (times register (literal 2)) (shiftRight (times element width) (literal 6))) (literal 63)
def elementShift (element width : MicroCExpr) : MicroCExpr := bitAnd (times element width) (literal 63)
def widthMask (width : MicroCExpr) : MicroCExpr := shiftRight (literal allOnes) (minus (literal 64) width)
def readElement (register element width : MicroCExpr) : MicroCExpr :=
  bitAnd (shiftRight (.arrayAccess (var "v") (vectorWord register element width)) (elementShift element width))
    (widthMask width)
def writeElement (register element width value : MicroCExpr) : MicroCStmt :=
  let index := vectorWord register element width
  .store (var "v") index
    (bitOr (bitAnd (.arrayAccess (var "v") index)
        (bitXor (literal allOnes) (shiftLeft (widthMask width) (elementShift element width))))
      (shiftLeft (bitAnd value (widthMask width)) (elementShift element width)))
def signOf (width : MicroCExpr) : MicroCExpr := shiftLeft (literal 1) (minus width (literal 1))
def signExtendElement (e width : MicroCExpr) : MicroCExpr := minus (bitXor e (signOf width)) (signOf width)
def maskBitOf (register element : MicroCExpr) : MicroCExpr :=
  bitAnd (shiftRight (.arrayAccess (var "v")
      (bitAnd (plus (times register (literal 2)) (shiftRight element (literal 6))) (literal 63)))
    (bitAnd element (literal 63))) (literal 1)
def maskBit (element : MicroCExpr) : MicroCExpr := maskBitOf (literal 0) element
def writeMaskBit (register element bit : MicroCExpr) : MicroCStmt :=
  let index := bitAnd (plus (times register (literal 2)) (shiftRight element (literal 6))) (literal 63)
  .store (var "v") index
    (bitOr (bitAnd (.arrayAccess (var "v") index)
        (bitXor (literal allOnes) (shiftLeft (literal 1) (bitAnd element (literal 63)))))
      (shiftLeft bit (bitAnd element (literal 63))))

def i : MicroCExpr := var "i"
def sew : MicroCExpr := var "sew"
def isOne (e : MicroCExpr) : MicroCExpr := equal e (literal 1)
def aligned (register : MicroCExpr) (group : String) : MicroCExpr :=
  isZero (bitAnd register (minus (var group) (literal 1)))

/-- `lmulBiased` is log2(LMUL) + 3, so LMUL 1/8 is 0 and 8 is 6; 7 marks the reserved encoding 4. -/
def decodeLmul (vlmul : MicroCExpr) : MicroCStmt :=
  switchOn vlmul [(0, assign "lmulBiased" (literal 3)), (1, assign "lmulBiased" (literal 4)),
    (2, assign "lmulBiased" (literal 5)), (3, assign "lmulBiased" (literal 6)), (5, assign "lmulBiased" (literal 0)),
    (6, assign "lmulBiased" (literal 1)), (7, assign "lmulBiased" (literal 2))] (assign "lmulBiased" (literal 7))

/-- The current vtype's SEW, register-group size and VLMAX; `vill` is 1 when vtype is illegal. -/
def vectorSetup : MicroCStmt := seqs [
  assign "vill" (shiftRight (var "vtype") (literal 63)),
  assign "vsew" (bitAnd (shiftRight (var "vtype") (literal 3)) (literal 7)),
  decodeLmul (bitAnd (var "vtype") (literal 7)),
  assign "sew" (shiftLeft (literal 8) (bitAnd (var "vsew") (literal 3))),
  .ite (less (var "lmulBiased") (literal 3)) (assign "groupRegisters" (literal 1))
    (assign "groupRegisters" (shiftLeft (literal 1) (bitAnd (minus (var "lmulBiased") (literal 3)) (literal 7)))),
  assign "vm" (field 25 1),
  assign "funct6" (field 26 6)]

/-- vsetvli, vsetivli and vsetvl. A reserved vtype sets vill and vl 0 (sail's IllegalVtype_SetVill). -/
def vectorConfigure (defect : Defect) : MicroCStmt :=
  let decide := seqs [
    assign "newSew" (bitAnd (shiftRight (var "newVtype") (literal 3)) (literal 7)),
    decodeLmul (bitAnd (var "newVtype") (literal 7)),
    assign "vlmax" (shiftLeft (literal 1) (bitAnd (minus (plus (literal 1) (var "lmulBiased")) (var "newSew")) (literal 63))),
    -- vsetvli x0, x0 keeps vl, and is reserved (so sets vill) when it would change VLMAX.
    .ite (either (either (either (negate (isZero (shiftRight (var "newVtype") (literal 8))))
          (equal (var "lmulBiased") (literal 7)))
        (either (less (literal 3) (var "newSew")) (less (var "lmulBiased") (var "newSew"))))
        (both (isOne (var "keepVl")) (either (isOne (var "vill")) (negate (equal (var "vlmax") (var "oldVlmax"))))))
      (seqs [assign "vtype" (literal signBit), assign "vl" (literal 0)])
      (seqs [
        assign "vtype" (var "newVtype"),
        .ite (isOne (var "keepVl")) .skip
          (.ite (less (var "avl") (var "vlmax")) (assign "vl" (var "avl"))
            (if defect == .vlOffByOne then assign "vl" (plus (var "vlmax") (literal 1))
             else assign "vl" (var "vlmax")))]),
    assign "vstart" (literal 0),
    write (var "vl")]
  let avlFromRegister := .ite (negate (isZero (var "rs1"))) (assign "avl" a)
    (.ite (negate (isZero (var "rd"))) (assign "avl" (literal allOnes)) (assign "keepVl" (literal 1)))
  let oldVlmax := seqs [vectorSetup,
    assign "oldVlmax" (shiftLeft (literal 1) (bitAnd (minus (plus (literal 1) (var "lmulBiased")) (var "vsew")) (literal 63)))]
  seqs [assign "keepVl" (literal 0), oldVlmax,
  .ite (isZero (field 31 1))
    (seqs [assign "newVtype" (bitAnd (shiftRight (var "ins") (literal 20)) (literal 0x7ff)), avlFromRegister, decide])
    (.ite (equal (field 30 2) (literal 3))
      (seqs [assign "newVtype" (bitAnd (shiftRight (var "ins") (literal 20)) (literal 0x3ff)),
        assign "avl" (var "rs1"), decide])
      (.ite (equal (field 25 7) (literal 0x40)) (seqs [assign "newVtype" b, avlFromRegister, decide]) illegal))]

/-- The second operand of an OPIVV, OPIVI or OPIVX element: vs1[i], simm5 (uimm5 for shifts), or x[rs1]. -/
def rightOperand (unsignedImmediate : Bool) : MicroCStmt :=
  switchOn (var "f3") [
    (0, assign "right" (readElement (var "rs1") i sew)),
    (3, assign "right" (bitAnd (if unsignedImmediate then var "rs1" else signExtend (var "rs1") 5) (widthMask sew)))]
    (assign "right" (bitAnd a (widthMask sew)))

def signedLeft : MicroCExpr := signExtendElement (var "left") sew
def signedRight : MicroCExpr := signExtendElement (var "right") sew

/-- One element loop over [0, vl): `body` sees `left` (vs2[i]) and `right`, and is skipped for an inactive element
unless `allActive`. -/
def elementLoop (body : MicroCStmt) (unsignedImmediate : Bool := false) (allActive : Bool := false) : MicroCStmt :=
  let active := if allActive then literal 1 else bitOr (var "vm") (maskBit i)
  seqs [assign "i" (literal 0),
    .while_ (less i (var "vl")) (seqs [
      whenTrue (isOne active) (seqs [
        assign "left" (readElement (var "rs2") i sew), rightOperand unsignedImmediate, body]),
      assign "i" (plus i (literal 1))])]

def writeMask (condition : MicroCExpr) : MicroCStmt :=
  .ite condition (writeMaskBit (var "rd") i (literal 1)) (writeMaskBit (var "rd") i (literal 0))

def writeDestination (value : MicroCExpr) : MicroCStmt := writeElement (var "rd") i sew value
def chooseSigned (condition : MicroCExpr) (ifTrue ifFalse : MicroCExpr) : MicroCStmt :=
  .ite condition (writeDestination ifTrue) (writeDestination ifFalse)

def integerOperation (defect : Defect) : List (Nat × MicroCStmt) :=
  let lessSignedElements (x y : MicroCExpr) :=
    if defect == .unsignedLessThan then less x y else lessSigned (signExtendElement x sew) (signExtendElement y sew)
  [(0x00, writeDestination (plus (var "left") (var "right"))),
   (0x02, writeDestination (if defect == .swappedSubtract then minus (var "right") (var "left")
      else minus (var "left") (var "right"))),
   (0x03, writeDestination (minus (var "right") (var "left"))),
   (0x04, chooseSigned (less (var "right") (var "left")) (var "right") (var "left")),
   (0x05, chooseSigned (lessSigned signedRight signedLeft) (var "right") (var "left")),
   (0x06, chooseSigned (less (var "left") (var "right")) (var "right") (var "left")),
   (0x07, chooseSigned (lessSigned signedLeft signedRight) (var "right") (var "left")),
   (0x09, writeDestination (bitAnd (var "left") (var "right"))),
   (0x0a, writeDestination (bitOr (var "left") (var "right"))),
   (0x0b, writeDestination (bitXor (var "left") (var "right"))),
   (0x18, writeMask (equal (var "left") (var "right"))),
   (0x19, writeMask (negate (equal (var "left") (var "right")))),
   (0x1a, writeMask (less (var "left") (var "right"))),
   (0x1b, writeMask (lessSignedElements (var "left") (var "right"))),
   (0x1c, writeMask (negate (less (var "right") (var "left")))),
   (0x1d, writeMask (negate (lessSignedElements (var "right") (var "left")))),
   (0x1e, writeMask (less (var "right") (var "left"))),
   (0x1f, writeMask (lessSignedElements (var "right") (var "left")))]

def shiftOperation (defect : Defect) : List (Nat × MicroCStmt) :=
  let amount := bitAnd (var "right") (minus sew (literal 1))
  let logical := writeDestination (shiftRight (var "left") amount)
  let arithmetic := writeDestination (shiftRightArithmetic (signExtendElement (var "left") sew) amount)
  let swapped := defect == .shiftRightKindsSwapped
  [(0x25, writeDestination (shiftLeft (var "left") amount)),
   (0x28, if swapped then arithmetic else logical),
   (0x29, if swapped then logical else arithmetic)]

/-- `increment` gets sail's `get_fixed_rounding_incr` for shifting `value` right by `amount` (below 64) under vxrm:
round to nearest up, to nearest even, down, or to odd. -/
def roundingIncrement (defect : Defect) (value amount : MicroCExpr) : MicroCStmt :=
  let bitAt (n : MicroCExpr) := bitAnd (shiftRight value n) (literal 1)
  let lowBitsOf (n : MicroCExpr) := bitAnd value (minus (shiftLeft (literal 1) n) (literal 1))
  let half := bitAt (minus amount (literal 1))
  let setWhen (condition : MicroCExpr) := .ite condition (assign "increment" (literal 1)) (assign "increment" (literal 0))
  let mode := if defect == .roundingModeIgnored then literal 0 else var "vxrm"
  .ite (isZero amount) (assign "increment" (literal 0))
    (switchOn mode [
      (0, assign "increment" half),
      (1, setWhen (both (isOne half)
        (either (negate (isZero (lowBitsOf (minus amount (literal 1))))) (isOne (bitAt amount))))),
      (2, assign "increment" (literal 0))]
      (setWhen (both (isZero (bitAt amount)) (negate (isZero (lowBitsOf amount))))))

def saturated : MicroCStmt := assign "vxsat" (literal 1)
def largestSigned : MicroCExpr := minus (signOf sew) (literal 1)
def smallestSigned : MicroCExpr := minus (literal 0) (signOf sew)

/-- Writes the signed 64-bit `value` clamped to SEW bits, setting vxsat when it clamps. -/
def writeSaturatedSigned (value : MicroCExpr) : MicroCStmt :=
  .ite (lessSigned largestSigned value) (seqs [writeDestination largestSigned, saturated])
    (.ite (lessSigned value smallestSigned) (seqs [writeDestination smallestSigned, saturated]) (writeDestination value))

/-- The OPIV* fixed-point instructions at SEW: saturating add and subtract, vsmul, and the scaling shifts. An
overflow is found from the carry or the sign bits, so SEW 64 needs nothing wider. -/
def fixedPointOperation (defect : Defect) : List (Nat × MicroCStmt) :=
  let left := var "left"
  let right := var "right"
  let topBit (e : MicroCExpr) := isOne (bitAnd (shiftRight e (minus sew (literal 1))) (literal 1))
  let clampToward := .ite (topBit left) (writeDestination smallestSigned) (writeDestination largestSigned)
  let amount := bitAnd right (minus sew (literal 1))
  [(0x20, seqs [assign "sum" (plus left right),
      .ite (less (bitAnd (var "sum") (widthMask sew)) left) (seqs [writeDestination (widthMask sew), saturated])
        (writeDestination (var "sum"))]),
   (0x21, seqs [assign "sum" (bitAnd (plus left right) (widthMask sew)),
      .ite (topBit (bitAnd (bitXor left (var "sum")) (bitXor right (var "sum")))) (seqs [clampToward, saturated])
        (writeDestination (var "sum"))]),
   -- sail 0.12's vssubu clamps an underflow to 0 without setting vxsat (Spike sets it); GuestRV follows sail.
   (0x22, .ite (less left right) (writeDestination (literal 0)) (writeDestination (minus left right))),
   (0x23, seqs [assign "sum" (bitAnd (minus left right) (widthMask sew)),
      .ite (topBit (bitAnd (bitXor left right) (bitXor left (var "sum")))) (seqs [clampToward, saturated])
        (writeDestination (var "sum"))]),
   -- vsmul exists only below SEW 64 in Zve64x, so the 2 * SEW product fits in 64 bits.
   (0x27, seqs [assign "product" (times signedLeft signedRight),
      roundingIncrement defect (var "product") (minus sew (literal 1)),
      writeSaturatedSigned (signExtendElement
        (bitAnd (plus (shiftRightArithmetic (var "product") (minus sew (literal 1))) (var "increment"))
          (widthMask (plus sew (literal 1)))) (plus sew (literal 1)))]),
   (0x2a, seqs [roundingIncrement defect left amount,
      writeDestination (plus (shiftRight left amount) (var "increment"))]),
   (0x2b, seqs [roundingIncrement defect left amount,
      writeDestination (plus (shiftRightArithmetic signedLeft amount) (var "increment"))])]

/-- Which funct6 values take which operand forms (OPIVV, OPIVX, OPIVI), as the spec's tables list them. -/
def formsOf (funct6 : Nat) : List Nat :=
  if [0x00, 0x09, 0x0a, 0x0b, 0x18, 0x19, 0x1c, 0x1d, 0x20, 0x21, 0x25, 0x28, 0x29, 0x2a, 0x2b].contains funct6 then
    [0, 3, 4]
  else if [0x02, 0x04, 0x05, 0x06, 0x07, 0x1a, 0x1b, 0x22, 0x23, 0x27].contains funct6 then [0, 4]
  else if [0x03].contains funct6 then [3, 4]
  else if [0x1e, 0x1f].contains funct6 then [3, 4]
  else []

def formAllowed (funct6 : Nat) : MicroCExpr :=
  (formsOf funct6).foldl (fun acc form => either acc (equal (var "f3") (literal form))) (.litBool false)

/-- OPIVV, OPIVI and OPIVX: element-wise integer work, compares into a mask, and vmerge/vmv.v. -/
def integerVector (defect : Defect) : MicroCStmt :=
  let isCompare := both (less (literal 0x17) (var "funct6")) (less (var "funct6") (literal 0x20))
  let arms := (integerOperation defect ++ shiftOperation defect ++ fixedPointOperation defect).map fun (funct6, body) =>
    let isShift := [0x25, 0x28, 0x29, 0x2a, 0x2b].contains funct6
    (funct6, .ite (formAllowed funct6) (elementLoop body (unsignedImmediate := isShift)) illegal)
  let merge := .ite (isZero (var "vm"))
    (seqs [whenTrue (isZero (var "rd")) illegal,
      whenTrue (equal (var "status") (literal 0))
        (elementLoop (.ite (isOne (maskBit i)) (writeDestination (var "right")) (writeDestination (var "left")))
          (allActive := true))])
    (.ite (isZero (var "rs2")) (elementLoop (writeDestination (var "right")) (allActive := true)) illegal)
  -- Destinations and sources are register groups, aligned to the group size; a compare's destination is a mask.
  let groupsAligned := both (aligned (var "rs2") "groupRegisters")
    (both (either (negate (equal (var "f3") (literal 0))) (aligned (var "rs1") "groupRegisters"))
      (either (both isCompare (negate (equal (var "funct6") (literal 0x17)))) (aligned (var "rd") "groupRegisters")))
  let maskOverlap := both (isZero (var "vm")) (both (isZero (var "rd"))
    (negate (both isCompare (negate (equal (var "funct6") (literal 0x17))))))
  let multiplyAtSew64 := both (equal (var "funct6") (literal 0x27)) (equal (var "vsew") (literal 3))
  .ite (either (either (negate groupsAligned) maskOverlap) multiplyAtSew64) illegal
    (switchOn (var "funct6") ((0x17, merge) :: arms) illegal)

/-- vadc, vmadc, vsbc and vmsbc (OPIVV, OPIVX, OPIVI funct6 0x10 to 0x13). vm = 0 takes the carry or borrow in from
v0; vadc and vsbc have no vm = 1 form. vmadc and vmsbc write a mask, so their destination is any register. -/
def carryVector (defect : Defect) : MicroCStmt :=
  let left := var "left"
  let right := var "right"
  let carryIn := if defect == .carryInIgnored then literal 0 else bitAnd (bitXor (var "vm") (literal 1)) (maskBit i)
  let writesMask := isOne (bitAnd (var "funct6") (literal 1))
  let isSubtract := isOne (bitAnd (shiftRight (var "funct6") (literal 1)) (literal 1))
  let formOk := either (isZero (var "f3")) (either (equal (var "f3") (literal 4))
    (both (equal (var "f3") (literal 3)) (negate isSubtract)))
  -- Carry out of left + right + carry, or borrow out of left - right - carry, at SEW, with nothing wider than 64 bits.
  let outOf := .ite isSubtract
    (seqs [assign "sum" (bitAnd (minus left right) (widthMask sew)),
      .ite (either (less left right) (less (var "sum") (var "carry"))) (assign "carryOut" (literal 1))
        (assign "carryOut" (literal 0))])
    (seqs [assign "sum" (bitAnd (plus left right) (widthMask sew)),
      .ite (either (less (var "sum") left) (less (bitAnd (plus (var "sum") (var "carry")) (widthMask sew)) (var "sum")))
        (assign "carryOut" (literal 1)) (assign "carryOut" (literal 0))])
  let body := seqs [
    .ite (isOne carryIn) (assign "carry" (literal 1)) (assign "carry" (literal 0)),
    .ite writesMask (seqs [outOf, writeMaskBit (var "rd") i (var "carryOut")])
      (.ite isSubtract (writeDestination (minus (minus left right) (var "carry")))
        (writeDestination (plus (plus left right) (var "carry"))))]
  let groupsAligned := both (aligned (var "rs2") "groupRegisters")
    (both (either (negate (isZero (var "f3"))) (aligned (var "rs1") "groupRegisters"))
      (either writesMask (aligned (var "rd") "groupRegisters")))
  let sumNeedsCarry := both (negate writesMask) (either (isOne (var "vm")) (isZero (var "rd")))
  .ite (both (both formOk groupsAligned) (negate sumNeedsCarry)) (elementLoop body (allActive := true)) illegal

/-- The mask logical instructions (OPMVV funct6 0x18 to 0x1f, vm = 1 only), bit by bit over [0, vl). -/
def maskLogical : MicroCStmt :=
  let left := maskBitOf (var "rs2") i
  let right := maskBitOf (var "rs1") i
  let flip (e : MicroCExpr) := bitXor e (literal 1)
  let arms : List (Nat × MicroCExpr) := [(0x18, bitAnd left (flip right)), (0x19, bitAnd left right),
    (0x1a, bitOr left right), (0x1b, bitXor left right), (0x1c, bitOr left (flip right)),
    (0x1d, flip (bitAnd left right)), (0x1e, flip (bitOr left right)), (0x1f, flip (bitXor left right))]
  .ite (isOne (var "vm"))
    (seqs [assign "i" (literal 0),
      .while_ (less i (var "vl")) (seqs [
        switchOn (var "funct6") (arms.map fun (funct6, bit) => (funct6, writeMaskBit (var "rd") i bit)) .skip,
        assign "i" (plus i (literal 1))])])
    illegal

/-- VMUNARY0 (OPMVV funct6 0x14): vmsbf, vmsof, vmsif, viota and vid. The source mask is read from a copy taken
first, as sail reads it whole, so a destination that overlaps it cannot change what later elements see. -/
def maskUnary (defect : Defect) : MicroCStmt :=
  let sourceBit := bitAnd (shiftRight (.arrayAccess (var "scratch") (plus (literal 16) (bitAnd (shiftRight i (literal 6))
      (literal 1)))) (bitAnd i (literal 63))) (literal 1)
  let active := isOne (bitOr (var "vm") (maskBit i))
  let loop (body : MicroCStmt) := seqs [
    .store (var "scratch") (literal 16) (.arrayAccess (var "v") (times (var "rs2") (literal 2))),
    .store (var "scratch") (literal 17) (.arrayAccess (var "v") (plus (times (var "rs2") (literal 2)) (literal 1))),
    assign "found" (literal 0), assign "i" (literal 0),
    .while_ (less i (var "vl")) (seqs [whenTrue active body, assign "i" (plus i (literal 1))])]
  let setBefore (inclusive : Bool) :=
    let mark := .ite (isZero (var "found")) (writeMaskBit (var "rd") i (literal 1)) (writeMaskBit (var "rd") i (literal 0))
    let see := whenTrue (isOne sourceBit) (assign "found" (literal 1))
    loop (if inclusive then seqs [mark, see] else seqs [see, mark])
  let setOnly := loop (.ite (both (isOne sourceBit) (isZero (var "found")))
    (seqs [writeMaskBit (var "rd") i (literal 1), assign "found" (literal 1)]) (writeMaskBit (var "rd") i (literal 0)))
  let iota := loop (if defect == .iotaInclusive
    then seqs [whenTrue (isOne sourceBit) (assign "found" (plus (var "found") (literal 1))), writeDestination (var "found")]
    else seqs [writeDestination (var "found"), whenTrue (isOne sourceBit) (assign "found" (plus (var "found") (literal 1)))])
  let maskedIntoV0 := both (isZero (var "vm")) (isZero (var "rd"))
  let sourceIsDestination := equal (var "rd") (var "rs2")
  let destinationGroup := aligned (var "rd") "groupRegisters"
  .ite maskedIntoV0 illegal
    (switchOn (var "rs1") [
      (0x01, .ite sourceIsDestination illegal (setBefore false)),
      (0x02, .ite sourceIsDestination illegal setOnly),
      (0x03, .ite sourceIsDestination illegal (setBefore true)),
      (0x10, .ite (either sourceIsDestination (negate destinationGroup)) illegal iota),
      (0x11, .ite (both (isZero (var "rs2")) destinationGroup) (loop (writeDestination i)) illegal)] illegal)

/-- OPMVV: the reductions, vmv.x.s, vcpop.m, vfirst.m and the mask instructions. -/
def maskedVector (defect : Defect) : MicroCStmt :=
  let reduce (combine : MicroCStmt) := seqs [
    assign "accumulator" (if defect == .reductionWithoutScalar then literal 0 else readElement (var "rs1") (literal 0) sew),
    assign "i" (literal 0),
    .while_ (less i (var "vl")) (seqs [
      whenTrue (isOne (bitOr (var "vm") (maskBit i)))
        (seqs [assign "left" (readElement (var "rs2") i sew), combine]),
      assign "i" (plus i (literal 1))]),
    whenTrue (less (literal 0) (var "vl")) (writeElement (var "rd") (literal 0) sew (var "accumulator"))]
  let combineWith (value : MicroCExpr) := assign "accumulator" (bitAnd value (widthMask sew))
  let accumulator := var "accumulator"
  let pick (condition : MicroCExpr) := whenTrue condition (assign "accumulator" (var "left"))
  let reductions : List (Nat × MicroCStmt) := [
    (0x00, reduce (combineWith (plus accumulator (var "left")))),
    (0x01, reduce (combineWith (bitAnd accumulator (var "left")))),
    (0x02, reduce (combineWith (bitOr accumulator (var "left")))),
    (0x03, reduce (combineWith (bitXor accumulator (var "left")))),
    (0x04, reduce (pick (less (var "left") accumulator))),
    (0x05, reduce (pick (lessSigned signedLeft (signExtendElement accumulator sew)))),
    (0x06, reduce (pick (less accumulator (var "left")))),
    (0x07, reduce (pick (lessSigned (signExtendElement accumulator sew) signedLeft)))]
  let maskLoop (body : MicroCStmt) := seqs [assign "i" (literal 0),
    .while_ (less i (var "vl")) (seqs [
      whenTrue (isOne (bitAnd (bitOr (var "vm") (maskBit i)) (maskBitOf (var "rs2") i))) body,
      assign "i" (plus i (literal 1))])]
  -- VWXUNARY0: vmv.x.s, and vcpop.m and vfirst.m, whose source is a mask like v0, so v0 may be both.
  let moveToScalar := switchOn (var "rs1") [
    (0x00, .ite (isOne (var "vm")) (write (signExtendElement (readElement (var "rs2") (literal 0) sew) sew)) illegal),
    (0x10, seqs [assign "accumulator" (literal 0),
      maskLoop (assign "accumulator" (plus (var "accumulator") (literal 1))), write (var "accumulator")]),
    (0x11, seqs [assign "accumulator" (literal allOnes),
      maskLoop (whenTrue (equal (var "accumulator") (literal allOnes)) (assign "accumulator" i)),
      write (var "accumulator")])] illegal
  .ite (both (less (var "funct6") (literal 8)) (negate (aligned (var "rs2") "groupRegisters"))) illegal
    (switchOn (var "funct6") ((0x10, moveToScalar) :: (0x14, maskUnary defect) :: reductions ++
      (List.range 8).map fun k => (0x18 + k, maskLogical)) illegal)

/-- OPMVX: vmv.s.x. -/
def scalarToVector : MicroCStmt :=
  .ite (both (equal (var "funct6") (literal 0x10)) (both (isOne (var "vm")) (isZero (var "rs2"))))
    (whenTrue (less (literal 0) (var "vl")) (writeElement (var "rd") (literal 0) sew a))
    illegal

/-- `quotient` and `remainder` of `dividend` by `divisor`, both below 2^SEW, by shift and subtract over SEW bits.
A zero divisor leaves a quotient of all ones and the dividend as remainder, which is what the spec asks of vdivu
and vremu. `carry` is the bit shifted out of `remainder`, set only when the divisor is above 2^63. -/
def unsignedDivide : MicroCStmt := seqs [
  assign "quotient" (literal 0), assign "remainder" (literal 0), assign "bitIndex" sew,
  .while_ (less (literal 0) (var "bitIndex")) (seqs [
    assign "bitIndex" (minus (var "bitIndex") (literal 1)),
    assign "carry" (shiftRight (var "remainder") (literal 63)),
    assign "remainder" (bitOr (shiftLeft (var "remainder") (literal 1))
      (bitAnd (shiftRight (var "dividend") (var "bitIndex")) (literal 1))),
    whenTrue (either (isOne (var "carry")) (negate (less (var "remainder") (var "divisor")))) (seqs [
      assign "remainder" (minus (var "remainder") (var "divisor")),
      assign "quotient" (bitOr (var "quotient") (shiftLeft (literal 1) (var "bitIndex")))])])]

/-- Signed division on magnitudes, then signs: the quotient's from both operands, the remainder's from the
dividend. The most negative element over -1 needs no case of its own: its magnitude 2^(SEW-1) divides to itself,
which negated is the dividend, with remainder 0. -/
def signedDivide (defect : Defect) : MicroCStmt :=
  let negativeOf (e : MicroCExpr) := shiftRight e (minus sew (literal 1))
  let magnitudeInto (name : String) (e : MicroCExpr) (negative : String) :=
    .ite (isOne (var negative)) (assign name (bitAnd (minus (literal 0) e) (widthMask sew))) (assign name e)
  seqs [
    assign "negativeDividend" (negativeOf (var "left")),
    assign "negativeDivisor" (negativeOf (var "right")),
    magnitudeInto "dividend" (var "left") "negativeDividend",
    magnitudeInto "divisor" (var "right") "negativeDivisor",
    unsignedDivide,
    whenTrue (negate (equal (var "negativeDividend") (var "negativeDivisor")))
      (assign "quotient" (minus (literal 0) (var "quotient"))),
    whenTrue (isOne (var (if defect == .remainderSignFromDivisor then "negativeDivisor" else "negativeDividend")))
      (assign "remainder" (minus (literal 0) (var "remainder")))]

/-- OPMVV and OPMVX funct6 0x20 and up that Zve64x has: multiply, multiply high, divide, remainder and multiply-add,
as .vv (`right` is vs1[i]) and .vx (`right` is x[rs1] cut to SEW). Zve64x leaves out the high multiplies at SEW 64,
so the high half of a product always fits in 64 bits. -/
def multiplyVector (defect : Defect) : MicroCStmt :=
  let left := var "left"
  let right := var "right"
  let old := var "old"
  let highHalf (product : MicroCExpr) := writeDestination (shiftRightArithmetic product sew)
  let divideThen (pick : MicroCStmt) := seqs [
    assign "dividend" left, assign "divisor" right, unsignedDivide, pick]
  let signedDivideThen (pick : MicroCStmt) :=
    .ite (isZero right) (seqs [assign "quotient" (literal allOnes), assign "remainder" left, pick])
      (seqs [signedDivide defect, pick])
  let arms : List (Nat × MicroCStmt) := [
    (0x20, divideThen (writeDestination (var "quotient"))),
    (0x21, signedDivideThen (writeDestination (var "quotient"))),
    (0x22, divideThen (writeDestination (var "remainder"))),
    (0x23, signedDivideThen (writeDestination (var "remainder"))),
    (0x24, writeDestination (shiftRight (times left right) sew)),
    (0x25, writeDestination (times left right)),
    (0x26, highHalf (times signedLeft right)),
    (0x27, highHalf (times signedLeft signedRight)),
    (0x29, writeDestination (plus (times right old) left)),
    (0x2b, writeDestination (minus left (times right old))),
    (0x2d, writeDestination (plus (times right left) old)),
    (0x2f, writeDestination (minus old (times right left)))]
  let body := seqs [
    .ite (equal (var "f3") (literal 2)) (assign "right" (readElement (var "rs1") i sew))
      (assign "right" (bitAnd a (widthMask sew))),
    assign "old" (readElement (var "rd") i sew),
    switchOn (var "funct6") arms .skip]
  let loop := seqs [assign "i" (literal 0),
    .while_ (less i (var "vl")) (seqs [
      whenTrue (isOne (bitOr (var "vm") (maskBit i)))
        (seqs [assign "left" (readElement (var "rs2") i sew), body]),
      assign "i" (plus i (literal 1))])]
  let known := arms.foldl (fun acc (funct6, _) => either acc (equal (var "funct6") (literal funct6))) (.litBool false)
  let highAtSew64 := both (equal sew (literal 64))
    (either (equal (var "funct6") (literal 0x24)) (either (equal (var "funct6") (literal 0x26))
      (equal (var "funct6") (literal 0x27))))
  let groupsAligned := both (aligned (var "rs2") "groupRegisters") (both (aligned (var "rd") "groupRegisters")
    (either (negate (equal (var "f3") (literal 2))) (aligned (var "rs1") "groupRegisters")))
  .ite (either (either (negate known) highAtSew64)
      (either (negate groupsAligned) (both (isZero (var "vm")) (isZero (var "rd"))))) illegal loop

/-- `into` gets the register count of a group whose EMUL is biased like `lmulBiased`; a fraction takes one. -/
def groupSizeInto (biased : MicroCExpr) (into : String) : MicroCStmt :=
  .ite (less biased (literal 3)) (assign into (literal 1))
    (assign into (shiftLeft (literal 1) (bitAnd (minus biased (literal 3)) (literal 7))))

/-- sail's `valid_reg_overlap` from a narrower source group to the wider destination group at `rd`: both aligned,
and an overlap only in the destination's highest registers, and only from a source of at least one register. -/
def widenOverlapAllowed (source : MicroCExpr) (sourceRegisters destinationRegisters : String)
    (sourceWhole : MicroCExpr) : MicroCExpr :=
  both (both (aligned source sourceRegisters) (aligned (var "rd") destinationRegisters))
    (either (either (negate (less (var "rd") (plus source (var sourceRegisters))))
        (negate (less source (plus (var "rd") (var destinationRegisters)))))
      (both (equal (plus source (var sourceRegisters)) (plus (var "rd") (var destinationRegisters))) sourceWhole))

/-- sail's `valid_src_overlap` for two source groups of different EEWs: aligned, and disjoint. -/
def disjointSources (first : MicroCExpr) (firstRegisters : String) (second : MicroCExpr) (secondRegisters : String) :
    MicroCExpr :=
  both (both (aligned first firstRegisters) (aligned second secondRegisters))
    (either (negate (less second (plus first (var firstRegisters))))
      (negate (less first (plus second (var secondRegisters)))))

def wideSew : MicroCExpr := times sew (literal 2)
def wideningReserved : MicroCExpr := either (equal (var "vsew") (literal 3)) (equal (var "lmulBiased") (literal 6))
def maskedIntoV0 : MicroCExpr := both (isZero (var "vm")) (isZero (var "rd"))
def wholeGroup : MicroCExpr := negate (less (var "lmulBiased") (literal 3))

/-- OPMVV and OPMVX funct6 0x30 and up: widening add and subtract (the .w forms take a wide vs2), multiply and
multiply-add, each element written at 2 * SEW. -/
def widenArithmetic (defect : Defect) : MicroCStmt :=
  let isVector := equal (var "f3") (literal 2)
  let wideSource := both (less (literal 0x33) (var "funct6")) (less (var "funct6") (literal 0x38))
  let left := var "left"
  let right := var "right"
  let old := var "old"
  let unsignedWhenPlanted (signed unsigned_ : MicroCExpr) :=
    if defect == .signedWideningZeroExtends then unsigned_ else signed
  let leftSigned := unsignedWhenPlanted (var "leftSigned") left
  let rightSigned := unsignedWhenPlanted (var "rightSigned") right
  let writeWide (value : MicroCExpr) := writeElement (var "rd") i wideSew value
  let addSubtract : List (Nat × MicroCStmt) := [
    (0, writeWide (plus left right)), (1, writeWide (plus leftSigned rightSigned)),
    (2, writeWide (minus left right)), (3, writeWide (minus leftSigned rightSigned))]
  let arms : List (Nat × MicroCStmt) :=
    addSubtract.map (fun (offset, body) => (0x30 + offset, body)) ++
    addSubtract.map (fun (offset, body) => (0x34 + offset, body)) ++ [
    (0x38, writeWide (times left right)),
    (0x3a, writeWide (times (var "leftSigned") right)),
    (0x3b, writeWide (times (var "leftSigned") (var "rightSigned"))),
    (0x3c, writeWide (plus (times right left) old)),
    (0x3d, writeWide (plus (times (var "rightSigned") (var "leftSigned")) old)),
    (0x3e, writeWide (plus (times right (var "leftSigned")) old)),
    (0x3f, writeWide (plus (times (var "rightSigned") left) old))]
  let body := seqs [
    .ite wideSource (seqs [assign "left" (readElement (var "rs2") i wideSew), assign "leftSigned" left])
      (seqs [assign "left" (readElement (var "rs2") i sew), assign "leftSigned" (signExtendElement left sew)]),
    .ite isVector (assign "right" (readElement (var "rs1") i sew)) (assign "right" (bitAnd a (widthMask sew))),
    assign "rightSigned" (signExtendElement right sew),
    assign "old" (readElement (var "rd") i wideSew),
    switchOn (var "funct6") arms .skip]
  let loop := seqs [assign "i" (literal 0),
    .while_ (less i (var "vl")) (seqs [
      whenTrue (isOne (bitOr (var "vm") (maskBit i))) body,
      assign "i" (plus i (literal 1))])]
  -- 0x39 is reserved, and vwmaccus has only the .vx form.
  let known := both (negate (equal (var "funct6") (literal 0x39)))
    (either (negate (equal (var "funct6") (literal 0x3e))) (negate isVector))
  let allowedWhen (condition : MicroCExpr) := .ite condition (assign "allowed" (literal 1)) (assign "allowed" (literal 0))
  let overlapsAllowed := .ite wideSource
    (.ite isVector
      (allowedWhen (both (widenOverlapAllowed (var "rs1") "groupRegisters" "wideRegisters" wholeGroup)
        (disjointSources (var "rs2") "wideRegisters" (var "rs1") "groupRegisters")))
      (allowedWhen (both (aligned (var "rs2") "wideRegisters") (aligned (var "rd") "wideRegisters"))))
    (allowedWhen (both (widenOverlapAllowed (var "rs2") "groupRegisters" "wideRegisters" wholeGroup)
      (either (negate isVector) (widenOverlapAllowed (var "rs1") "groupRegisters" "wideRegisters" wholeGroup))))
  seqs [groupSizeInto (plus (var "lmulBiased") (literal 1)) "wideRegisters", overlapsAllowed,
    .ite (either (either (negate known) wideningReserved) (either maskedIntoV0 (negate (isOne (var "allowed")))))
      illegal loop]

/-- vwredsumu and vwredsum (OPIVV 0x30 and 0x31): vs1[0] plus the active elements of vs2, extended, at 2 * SEW. The
destination is one register and may be v0. -/
def widenReduction : MicroCStmt :=
  let extended := .ite (equal (var "funct6") (literal 0x31)) (assign "left" (signExtendElement (var "left") sew)) .skip
  .ite (either (equal (var "vsew") (literal 3)) (negate (aligned (var "rs2") "groupRegisters"))) illegal
    (whenTrue (less (literal 0) (var "vl")) (seqs [
      assign "accumulator" (readElement (var "rs1") (literal 0) wideSew),
      assign "i" (literal 0),
      .while_ (less i (var "vl")) (seqs [
        whenTrue (isOne (bitOr (var "vm") (maskBit i))) (seqs [
          assign "left" (readElement (var "rs2") i sew), extended,
          assign "accumulator" (plus (var "accumulator") (var "left"))]),
        assign "i" (plus i (literal 1))]),
      writeElement (var "rd") (literal 0) wideSew (var "accumulator")]))

/-- vnsrl, vnsra, vnclipu and vnclip (.wv, .wx, .wi): a 2 * SEW vs2 element shifted right by the low log2(2 * SEW)
bits of the operand, cut (or, for the clips, rounded and clamped) to SEW. The destination may overlap only the lowest register of vs2. -/
def narrowShift (defect : Defect) : MicroCStmt :=
  let narrowAllowed := both (both (aligned (var "rs2") "wideRegisters") (aligned (var "rd") "groupRegisters"))
    (either (negate (less (var "rs2") (var "rd"))) (negate (less (var "rd") (plus (var "rs2") (var "wideRegisters")))))
  let vectorAllowed := either (negate (isZero (var "f3")))
    (disjointSources (var "rs2") "wideRegisters" (var "rs1") "groupRegisters")
  let amount := bitAnd (var "right") (minus wideSew (literal 1))
  let arithmetic := shiftRightArithmetic (signExtendElement (var "left") wideSew) amount
  let clipUnsigned := seqs [roundingIncrement defect (var "left") amount,
    assign "sum" (plus (shiftRight (var "left") amount) (var "increment")),
    .ite (less (widthMask sew) (var "sum")) (seqs [writeDestination (widthMask sew), saturated])
      (writeDestination (var "sum"))]
  let clipSigned := seqs [roundingIncrement defect (var "left") amount,
    writeSaturatedSigned (signExtendElement (bitAnd (plus arithmetic (var "increment")) (widthMask wideSew)) wideSew)]
  let shifted := switchOn (var "funct6") [(0x2c, writeDestination (shiftRight (var "left") amount)),
    (0x2d, writeDestination arithmetic), (0x2e, clipUnsigned)] clipSigned
  let loop := seqs [assign "i" (literal 0),
    .while_ (less i (var "vl")) (seqs [
      whenTrue (isOne (bitOr (var "vm") (maskBit i)))
        (seqs [assign "left" (readElement (var "rs2") i wideSew), rightOperand true, shifted]),
      assign "i" (plus i (literal 1))])]
  seqs [groupSizeInto (plus (var "lmulBiased") (literal 1)) "wideRegisters",
    .ite (either (either wideningReserved maskedIntoV0) (negate (both narrowAllowed vectorAllowed))) illegal loop]

/-- vzext and vsext (OPMVV 0x12, vs1 2 to 7): each SEW element from an element of SEW / 2, 4 or 8 in vs2. -/
def extendVector (defect : Defect) : MicroCStmt :=
  let narrowSew := shiftRight sew (var "extendShift")
  let loop := seqs [assign "i" (literal 0),
    .while_ (less i (var "vl")) (seqs [
      whenTrue (isOne (bitOr (var "vm") (maskBit i))) (seqs [
        assign "left" (readElement (var "rs2") i narrowSew),
        if defect == .signedWideningZeroExtends then writeDestination (var "left")
        else .ite (isOne (bitAnd (var "rs1") (literal 1)))
          (writeDestination (signExtendElement (var "left") narrowSew)) (writeDestination (var "left"))]),
      assign "i" (plus i (literal 1))])]
  seqs [
    switchOn (var "rs1") [(2, assign "extendShift" (literal 3)), (3, assign "extendShift" (literal 3)),
      (4, assign "extendShift" (literal 2)), (5, assign "extendShift" (literal 2)),
      (6, assign "extendShift" (literal 1)), (7, assign "extendShift" (literal 1))] (assign "extendShift" (literal 9)),
    groupSizeInto (minus (var "lmulBiased") (var "extendShift")) "narrowRegisters",
    .ite (either (either (less (literal 3) (var "extendShift")) (less (var "vsew") (var "extendShift")))
        (either (either (less (var "lmulBiased") (var "extendShift")) maskedIntoV0)
          (negate (widenOverlapAllowed (var "rs2") "narrowRegisters" "groupRegisters"
            (negate (less (minus (var "lmulBiased") (var "extendShift")) (literal 3)))))))
      illegal loop]

/-- vaaddu, vaadd, vasubu and vasub (OPMVV and OPMVX 0x08 to 0x0b): (vs2[i] plus or minus the operand) / 2 rounded by vxrm. The
SEW + 1 bit sum is never formed: half of each operand plus or minus a carry gives its upper SEW bits, and the low
bit is the operands' xor. -/
def averageVector (defect : Defect) : MicroCStmt :=
  let left := var "left"
  let right := var "right"
  let isSigned := isOne (bitAnd (var "funct6") (literal 1))
  let isSubtract := isOne (bitAnd (shiftRight (var "funct6") (literal 1)) (literal 1))
  let body := seqs [
    .ite (equal (var "f3") (literal 2)) (assign "right" (readElement (var "rs1") i sew))
      (assign "right" (bitAnd a (widthMask sew))),
    .ite isSigned
      (seqs [assign "leftHalf" (shiftRightArithmetic signedLeft (literal 1)),
        assign "rightHalf" (shiftRightArithmetic signedRight (literal 1))])
      (seqs [assign "leftHalf" (shiftRight left (literal 1)), assign "rightHalf" (shiftRight right (literal 1))]),
    .ite isSubtract
      (assign "sum" (minus (minus (var "leftHalf") (var "rightHalf"))
        (bitAnd (bitAnd (bitXor left (literal allOnes)) right) (literal 1))))
      (assign "sum" (plus (plus (var "leftHalf") (var "rightHalf")) (bitAnd (bitAnd left right) (literal 1)))),
    roundingIncrement defect (bitOr (shiftLeft (var "sum") (literal 1)) (bitAnd (bitXor left right) (literal 1)))
      (literal 1),
    writeDestination (plus (var "sum") (var "increment"))]
  let loop := seqs [assign "i" (literal 0),
    .while_ (less i (var "vl")) (seqs [
      whenTrue (isOne (bitOr (var "vm") (maskBit i))) (seqs [assign "left" (readElement (var "rs2") i sew), body]),
      assign "i" (plus i (literal 1))])]
  let groupsAligned := both (aligned (var "rs2") "groupRegisters") (both (aligned (var "rd") "groupRegisters")
    (either (negate (equal (var "f3") (literal 2))) (aligned (var "rs1") "groupRegisters")))
  .ite (either (negate groupsAligned) maskedIntoV0) illegal loop

/-- vmv1r.v, vmv2r.v, vmv4r.v and vmv8r.v (OPIVI 0x27, simm5 = registers - 1): whole registers copied, whatever vl
and SEW are. Aligned groups of one size are equal or disjoint, so copying upward is safe. -/
def wholeRegisterMove : MicroCStmt :=
  let registers := plus (var "rs1") (literal 1)
  let sizeAllowed := either (either (isZero (var "rs1")) (isOne (var "rs1")))
    (either (equal (var "rs1") (literal 3)) (equal (var "rs1") (literal 7)))
  let alignedTo (register : MicroCExpr) := isZero (bitAnd register (var "rs1"))
  .ite (both (both (isOne (var "vm")) sizeAllowed) (both (alignedTo (var "rs2")) (alignedTo (var "rd"))))
    (seqs [assign "i" (literal 0),
      .while_ (less i (times registers (literal 2))) (seqs [
        .store (var "v") (bitAnd (plus (times (var "rd") (literal 2)) i) (literal 63))
          (.arrayAccess (var "v") (bitAnd (plus (times (var "rs2") (literal 2)) i) (literal 63))),
        assign "i" (plus i (literal 1))])])
    illegal

/-- A masked instruction that also reads v0 as a vector source reads one register at two EEWs (the mask's is 1),
which the spec reserves; sail traps it. -/
def maskReadAsSource : MicroCExpr :=
  both (isZero (var "vm")) (both
    (negate (both (equal (var "f3") (literal 2))
      (either (equal (var "funct6") (literal 0x10)) (equal (var "funct6") (literal 0x14)))))
    (either (isZero (var "rs2"))
      (both (either (equal (var "f3") (literal 0)) (equal (var "f3") (literal 2))) (isZero (var "rs1")))))

def operateVector (defect : Defect) : MicroCStmt :=
  let integer := .ite (both (less (literal 0x2b) (var "funct6")) (less (var "funct6") (literal 0x30))) (narrowShift defect)
    (.ite (both (isZero (var "f3")) (either (equal (var "funct6") (literal 0x30)) (equal (var "funct6") (literal 0x31))))
      widenReduction
      (.ite (both (equal (var "f3") (literal 3)) (equal (var "funct6") (literal 0x27))) wholeRegisterMove
        (.ite (both (less (literal 0x0f) (var "funct6")) (less (var "funct6") (literal 0x14))) (carryVector defect)
          (integerVector defect))))
  let isAverage := both (less (literal 7) (var "funct6")) (less (var "funct6") (literal 0x0c))
  let multiplyOrWiden := .ite (less (var "funct6") (literal 0x30)) (multiplyVector defect) (widenArithmetic defect)
  .ite (equal (var "f3") (literal 7)) (vectorConfigure defect)
    (seqs [vectorSetup,
      .ite (either (either (isOne (var "vill")) (negate (isZero (var "vstart")))) maskReadAsSource) illegal
        (switchOn (var "f3") [(0, integer), (3, integer), (4, integer),
          (2, .ite (equal (var "funct6") (literal 0x12)) (extendVector defect)
            (.ite isAverage (averageVector defect)
              (.ite (less (var "funct6") (literal 0x20)) (maskedVector defect) multiplyOrWiden))),
          (6, .ite isAverage (averageVector defect)
            (.ite (less (var "funct6") (literal 0x20)) scalarToVector multiplyOrWiden))] illegal)])

/-- Zve64x loads and stores as sail-riscv 0.12 decodes, checks and orders them. `kind` is 0 unit-stride, 1 whole
register, 2 mask, 3 fault-only-first, 4 strided, 5 indexed, 9 reserved. Every kind runs one loop over elements and,
within an element, over its segment's fields; a fault stops it with vstart at the element, except that
fault-only-first past element 0 trims vl instead, and still tries that element's later fields as sail does. -/
def vectorMemory (defect : Defect) (isStore : Bool) : MicroCStmt :=
  let kindOf := assign "kind" (literal 9)
  let decodeKind := .ite (isZero (field 28 1))
    (switchOn (field 26 2) [
      (0, switchOn (var "rs2") [(0, assign "kind" (literal 0)), (8, assign "kind" (literal 1)),
        (0xb, assign "kind" (literal 2)), (0x10, assign "kind" (literal (if isStore then 9 else 3)))] kindOf),
      (2, assign "kind" (literal 4))]
      (assign "kind" (literal 5)))
    kindOf
  let eewCode := switchOn (var "f3") [(0, assign "eewCode" (literal 0)), (5, assign "eewCode" (literal 1)),
    (6, assign "eewCode" (literal 2)), (7, assign "eewCode" (literal 3))] (assign "eewCode" (literal 9))
  let groupOf (biased registers : String) : MicroCStmt :=
    .ite (less (var biased) (literal 3)) (assign registers (literal 1))
      (assign registers (shiftLeft (literal 1) (bitAnd (minus (var biased) (literal 3)) (literal 7))))
  let flag (condition : MicroCExpr) : MicroCStmt := whenTrue condition (assign "bad" (literal 1))
  let maskedDestinationIsMask := both (isZero (var "vm")) (isZero (var "rd"))
  let beyondVlmax := negate (less (var "vstart") (var "vlmax"))
  let disjoint := either (less (plus (var "rs2") (var "indexRegisters")) (plus (var "rd") (literal 1)))
    (less (plus (var "rd") (var "groupRegisters")) (plus (var "rs2") (literal 1)))
  -- Unit-stride, fault-only-first and strided: EMUL = EEW / SEW * LMUL, kept biased like LMUL.
  let sequential := seqs [
    assign "emulBiased" (minus (plus (var "lmulBiased") (var "eewCode")) (var "vsew")),
    groupOf "emulBiased" "fieldRegisters",
    assign "dataCode" (var "eewCode"), assign "loopFields" (var "fields"), assign "evl" (var "vl"),
    flag (either (isOne (var "vill")) (less (literal 6) (var "emulBiased"))),
    flag (either (negate (aligned (var "rd") "fieldRegisters"))
      (less (literal 8) (times (var "fields") (var "fieldRegisters")))),
    flag beyondVlmax,
    if isStore then flag (both (equal (var "kind") (literal 4)) maskedDestinationIsMask)
    else flag maskedDestinationIsMask]
  let wholeRegister := seqs [
    assign "dataCode" (var "eewCode"), assign "loopFields" (literal 1), assign "fieldRegisters" (literal 0),
    assign "evl" (times (var "fields") (shiftRight (literal 16) (bitAnd (var "eewCode") (literal 3)))),
    flag (either (isZero (var "vm")) (negate (isZero (bitAnd (var "fields") (minus (var "fields") (literal 1)))))),
    flag (negate (isZero (bitAnd (var "rd") (minus (var "fields") (literal 1))))),
    if isStore then flag (negate (isZero (var "f3"))) else .skip,
    flag (negate (less (var "vstart") (var "evl")))]
  let maskMemory := seqs [
    assign "dataCode" (literal 0), assign "loopFields" (literal 1), assign "fieldRegisters" (literal 0),
    assign "evl" (shiftRight (plus (var "vl") (literal 7)) (literal 3)),
    flag (either (negate (isOne (var "fields"))) (either (isZero (var "vm")) (negate (isZero (var "f3"))))),
    flag (either (isOne (var "vill")) (negate (less (var "vstart") (literal 16))))]
  -- Indexed: data EEW = SEW at LMUL, index EEW from the width at EMUL = EEW / SEW * LMUL.
  let indexed := seqs [
    assign "indexBiased" (minus (plus (var "lmulBiased") (var "eewCode")) (var "vsew")),
    groupOf "indexBiased" "indexRegisters",
    assign "dataCode" (var "vsew"), assign "loopFields" (var "fields"), assign "evl" (var "vl"),
    assign "fieldRegisters" (var "groupRegisters"),
    flag (either (isOne (var "vill")) (less (literal 6) (var "indexBiased"))),
    flag (less (literal 8) (times (var "fields") (var "groupRegisters"))),
    flag beyondVlmax,
    flag (either (negate (aligned (var "rs2") "indexRegisters")) (negate (aligned (var "rd") "groupRegisters"))),
    flag (both (isZero (var "vm")) (either (isZero (var "rs2")) (isZero (var "rd")))),
    if isStore then flag (both (negate (equal (var "eewCode") (var "vsew"))) (negate disjoint))
    else flag (negate disjoint)]
  let width := shiftLeft (literal 8) (var "dataCode")
  let unitAddress := plus a (shiftLeft (plus (times i (var "loopFields")) (var "j")) (var "dataCode"))
  let fieldOffset := shiftLeft (var "j") (var "dataCode")
  let indexWidth := shiftLeft (literal 8) (bitAnd (var "eewCode") (literal 3))
  let index := bitAnd
    (shiftRight (.arrayAccess (var "scratch") (bitAnd (shiftRight (times i indexWidth) (literal 6)) (literal 15)))
      (bitAnd (times i indexWidth) (literal 63)))
    (widthMask indexWidth)
  let address := switchOn (var "kind") [
      (4, assign "address" (if defect == .strideIgnored then unitAddress
        else plus (plus a (times i (var "stride"))) fieldOffset)),
      (5, assign "address" (plus (plus a index) fieldOffset))]
    (assign "address" unitAddress)
  let access (bytes : Nat) : MicroCStmt :=
    .ite (inArena (var "address") bytes)
      (seqs [assign "offset" (minus (var "address") (var "guestBase")),
        if isStore then storeValue bytes
        else seqs [loadValue bytes, writeElement (var "fieldRegister") i width (var "value")]])
      (seqs [if isStore then storeBelowEnd (var "address") bytes else .skip, assign "faulted" (literal 1)])
  let snapshotMask := bitAnd (shiftRight (.arrayAccess (var "scratch") (plus (literal 16) (bitAnd (shiftRight i (literal 6))
    (literal 1)))) (bitAnd i (literal 63))) (literal 1)
  let active := if defect == .maskIgnored then literal 1
    else either (isOne (var "vm")) (isOne snapshotMask)
  let activeFor := either (both (less (var "kind") (literal 3)) (less (literal 0) (var "kind"))) active
  let segmentField := seqs [
    address,
    assign "fieldRegister" (bitAnd (plus (var "rd") (times (var "j") (var "fieldRegisters"))) (literal 31)),
    if isStore then assign "b" (readElement (var "fieldRegister") i width) else .skip,
    assign "faulted" (literal 0),
    switchOn (var "dataCode") [(0, access 1), (1, access 2), (2, access 4)] (access 8),
    whenTrue (isOne (var "faulted"))
      (.ite (both (equal (var "kind") (literal 3)) (less (literal 0) i))
        (seqs [assign "vl" i, assign "trimmed" (literal 1)])
        (seqs [trap (if isStore then storeAccessFault else loadAccessFault), assign "vstart" i])),
    assign "j" (plus (var "j") (literal 1))]
  let body := seqs [
    assign "stride" b,
    -- sail reads the mask and the whole index group before the first access; a segment's later fields, which wrap
    -- past v31, may overwrite either.
    .store (var "scratch") (literal 16) (.arrayAccess (var "v") (literal 0)),
    .store (var "scratch") (literal 17) (.arrayAccess (var "v") (literal 1)),
    whenTrue (equal (var "kind") (literal 5)) (seqs [
      assign "k" (literal 0),
      .while_ (less (var "k") (times (var "indexRegisters") (literal 2))) (seqs [
        .store (var "scratch") (var "k")
          (.arrayAccess (var "v") (bitAnd (plus (times (var "rs2") (literal 2)) (var "k")) (literal 63))),
        assign "k" (plus (var "k") (literal 1))])]),
    assign "trimmed" (literal 0),
    assign "i" (var "vstart"),
    .while_ (both (less i (var "evl")) (both (equal (var "status") (literal 0)) (isZero (var "trimmed"))))
      (seqs [
        whenTrue activeFor (seqs [
          assign "j" (literal 0),
          .while_ (both (less (var "j") (var "loopFields")) (equal (var "status") (literal 0))) segmentField]),
        assign "i" (plus i (literal 1))]),
    whenTrue (equal (var "status") (literal 0)) (assign "vstart" (literal 0))]
  seqs [vectorSetup, eewCode, decodeKind,
    assign "fields" (plus (field 29 3) (literal 1)),
    assign "vlmax" (shiftLeft (literal 1) (bitAnd (minus (plus (var "lmulBiased") (literal 1)) (var "vsew")) (literal 63))),
    assign "bad" (literal 0),
    flag (either (equal (var "eewCode") (literal 9)) (equal (var "kind") (literal 9))),
    switchOn (var "kind") [(1, wholeRegister), (2, maskMemory), (5, indexed)] sequential,
    .ite (isOne (var "bad")) illegal body]

/-- Zicsr for the vector CSRs, the only ones a user-mode hart here has; every other CSR is an illegal instruction. -/
def vectorCsr : MicroCStmt :=
  let csr := shiftRight (var "ins") (literal 20)
  let readOnly := less (literal 0xc1f) (var "csr")
  let current := switchOn (var "csr") [
    (0x008, assign "current" (var "vstart")), (0x009, assign "current" (var "vxsat")),
    (0x00a, assign "current" (var "vxrm")),
    (0x00f, assign "current" (bitOr (shiftLeft (var "vxrm") (literal 1)) (var "vxsat"))),
    (0xc20, assign "current" (var "vl")), (0xc21, assign "current" (var "vtype")),
    (0xc22, assign "current" (literal vectorRegisterBytes))] (assign "known" (literal 0))
  let source := .ite (isZero (bitAnd (var "f3") (literal 4))) (assign "source" a) (assign "source" (var "rs1"))
  let newValue := switchOn (bitAnd (var "f3") (literal 3)) [(1, assign "newValue" (var "source")),
    (2, assign "newValue" (bitOr (var "current") (var "source")))]
    (assign "newValue" (bitAnd (var "current") (bitXor (literal allOnes) (var "source"))))
  let store := switchOn (var "csr") [
    (0x008, assign "vstart" (bitAnd (var "newValue") (literal 127))),
    (0x009, assign "vxsat" (bitAnd (var "newValue") (literal 1))),
    (0x00a, assign "vxrm" (bitAnd (var "newValue") (literal 3))),
    (0x00f, seqs [assign "vxrm" (bitAnd (shiftRight (var "newValue") (literal 1)) (literal 3)),
      assign "vxsat" (bitAnd (var "newValue") (literal 1))])] .skip
  let writes := either (equal (bitAnd (var "f3") (literal 3)) (literal 1)) (negate (isZero (var "rs1")))
  seqs [assign "csr" csr, assign "known" (literal 1), current,
    .ite (either (isZero (var "known")) (both writes readOnly)) illegal
      (seqs [source, newValue, whenTrue writes store, write (var "current")])]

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

def execute (defect : Defect) : MicroCStmt :=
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
      (.ite (equal (var "ins") (literal 0x00100073)) (trap breakpoint)
        (.ite (both (negate (isZero (var "f3"))) (negate (equal (var "f3") (literal 4)))) vectorCsr illegal))),
    (0x57, operateVector defect),
    (0x07, vectorMemory defect false),
    (0x27, vectorMemory defect true)]
    illegal

/-- One instruction of a user-mode rv64i hart. -/
def step (defect : Defect := .none) : MicroCStmt := seqs [
  .ite (inArena (var "pc") 4)
    (seqs [assign "offset" (minus (var "pc") (var "guestBase")), loadValue 4, assign "ins" (var "value"),
      .ite (equal (bitAnd (var "ins") (literal 3)) (literal 3)) (seqs [decodeFields, execute defect]) illegal])
    (trap fetchAccessFault),
  whenTrue (equal (var "status") (literal 0)) (seqs [
    whenTrue (equal (var "writes") (literal 1)) (.store (var "x") (var "rd") (var "result")),
    .store (var "x") (literal 0) (literal 0),
    assign "pc" (var "next"),
    assign "count" (plus (var "count") (literal 1))])]

def runCondition : MicroCExpr := both (equal (var "status") (literal 0)) (less (var "count") (var "budget"))
def run (defect : Defect := .none) : MicroCStmt := .while_ runCondition (step defect)

/-! ## The hart record, shared by the Lean harness, the C print and the Slang print -/

/-- 64-bit words per hart in the `state` buffer: x0..x31, then these. -/
def stateWords : Nat := 128
def stateFields : List (String × Nat) :=
  [("pc", 32), ("status", 33), ("count", 34), ("budget", 35), ("guestBase", 36), ("memBytes", 37), ("memBase", 38),
   ("cause", 39), ("vl", 40), ("vtype", 41), ("vstart", 42), ("vxrm", 43), ("vxsat", 44)]
/-- The vector registers' 64 words follow the fields. -/
def vectorStateOffset : Nat := 64

/-! ## Printers -/

structure Target where
  /-- `true` prints Slang, `false` prints C. -/
  slang : Bool
  /-- A planted printer defect for the reverse control: arithmetic right shifts printed as logical ones. -/
  breakShiftRightArithmetic : Bool := false
  /-- A planted interpreter defect for the frontier's calibration. -/
  defect : Defect := .none

partial def printExpression (target : Target) : MicroCExpr → String
  | .litInt n => s!"{n}ull"
  | .litU32 n => s!"{n.toNat}ull"
  | .litBool value => if target.slang then (if value then "true" else "false") else (if value then "1" else "0")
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
  if target.breakShiftRightArithmetic then breakShiftsStatement (run target.defect) else run target.defect

def localNames (statement : MicroCStmt) : List String :=
  ((assignedNames statement).eraseDups.filter fun name => !(stateFields.map (·.1)).contains name)

def generatedHeader : String :=
  "Generated by guestrv_emit from Trust-Lean MicroC (V-Sekai-fire/trust-lean 39a6c26). Do not edit."

/-- The body shared by both prints: copy one hart in, run, copy it out. `hart` and `state` are bound by the caller. -/
def hartBody (target : Target) : String := Id.run do
  let mut out := "uint64_t x[32];\nuint64_t v[64];\nuint64_t scratch[18];\n"
  out := out ++ s!"for (uint r = 0; r < 32; r++) \{ x[r] = state[hart * {stateWords} + r]; }\n"
  out := out ++ s!"for (uint r = 0; r < 64; r++) \{ v[r] = state[hart * {stateWords} + {vectorStateOffset} + r]; }\n"
  for (name, index) in stateFields do
    out := out ++ s!"uint64_t {name} = state[hart * {stateWords} + {index}];\n"
  for name in localNames (printedRun target) do
    out := out ++ s!"uint64_t {name} = 0ull;\n"
  out := out ++ printStatement target (printedRun target) ++ "\n"
  out := out ++ s!"for (uint r = 0; r < 32; r++) \{ state[hart * {stateWords} + r] = x[r]; }\n"
  out := out ++ s!"for (uint r = 0; r < 64; r++) \{ state[hart * {stateWords} + {vectorStateOffset} + r] = v[r]; }\n"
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
