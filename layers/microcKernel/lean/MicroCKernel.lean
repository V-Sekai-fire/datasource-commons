/-
 * MicroCKernel.lean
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
# SIMT kernels in Trust-Lean MicroC

A kernel is a list of MicroC statements, its phases, with a barrier between each two, run once per lane of each
workgroup. `laneIndex` and `groupIndex` are variables every lane's environment binds. `evalKernel` is the meaning:
every lane in the given order up to the next barrier, then the next phase, lane variables kept apart, buffers and
shared arrays common. Arithmetic is Trust-Lean's `evalMicroC_uint32`, so a shift of 32 or more is an evaluation
error, not a printing problem.

Two printers give the same kernel to the GPU (Slang, then SPIR-V by `slangc`) and to the CPU (C with one lane loop
per phase, the work-item-loop form, which compiles to an `rv64imac` ELF).
-/
namespace MicroCKernel
open TrustLean

structure Array32 where
  name : String
  size : Nat
  deriving Repr

structure Kernel where
  name : String
  lanes : Nat
  groups : Nat
  buffers : List Array32
  shared : List Array32
  locals : List String
  phases : List MicroCStmt
  fuel : Nat := 4096

abbrev Mem := Std.HashMap String Value

def cell (array : String) (index : Nat) : String := array ++ "[" ++ toString index ++ "]"

def Kernel.arraySize (kernel : Kernel) (array : String) : Nat :=
  match (kernel.buffers ++ kernel.shared).find? (·.name == array) with
  | some a => a.size
  | none => 0

/-- The arrays a statement stores to; only their cells can change. -/
def storedArrays : MicroCStmt → List String
  | .store (.varRef array) _ _ => [array]
  | .seq a b => storedArrays a ++ storedArrays b
  | .ite _ a b => storedArrays a ++ storedArrays b
  | .while_ _ body => storedArrays body
  | _ => []

def runLane (kernel : Kernel) (memory laneVariables : Mem) (group lane : Nat) (phase : MicroCStmt) :
    Except String (Mem × Mem) :=
  let environment : MicroCEnv := fun name =>
    if name == "laneIndex" then .int lane
    else if name == "groupIndex" then .int group
    else match laneVariables.get? name with
      | some value => value
      | none => memory.getD name (.int 0)
  match evalMicroC_uint32 kernel.fuel environment phase with
  | some (.normal, after) =>
    let laneVariables := kernel.locals.foldl (fun m name => m.insert name (after name)) laneVariables
    let memory := (storedArrays phase).eraseDups.foldl (fun m array =>
      (List.range (kernel.arraySize array)).foldl (fun m index =>
        m.insert (cell array index) (after (cell array index))) m) memory
    .ok (memory, laneVariables)
  | some (outcome, _) => .error s!"{kernel.name}: a phase ended with {repr outcome}, not normally"
  | none => .error s!"{kernel.name}: evaluation error (an ill-typed value or a shift of 32 or more)"

/-- Runs every workgroup, lanes and groups in the order `order` gives. Shared arrays start at zero per group. -/
def evalKernel (kernel : Kernel) (order : List Nat → List Nat) (memory : Mem) : Except String Mem := do
  let mut memory := memory
  for group in order (List.range kernel.groups) do
    for array in kernel.shared do
      for index in List.range array.size do
        memory := memory.insert (cell array.name index) (.int 0)
    let mut laneVariables : Array Mem := Array.replicate kernel.lanes {}
    for phase in kernel.phases do
      for lane in order (List.range kernel.lanes) do
        let (m, v) ← runLane kernel memory laneVariables[lane]! group lane phase
        memory := m
        laneVariables := laneVariables.set! lane v
  return memory

def bufferWords (kernel : Kernel) (memory : Mem) (array : String) : List UInt32 :=
  (List.range (kernel.arraySize array)).map fun index =>
    match memory.getD (cell array index) (.int 0) with
    | .int n => UInt32.ofNat (n % 4294967296).toNat
    | .bool b => if b then 1 else 0

/-- A race-free kernel means the same thing in any lane order; forward against reverse is the check. -/
def raceCheck (kernel : Kernel) (memory : Mem) : Except String Mem := do
  -- On all-zero inputs most races write the values they read, so the check would pass blind.
  if kernel.buffers.all (fun array => (bufferWords kernel memory array.name).all (· == 0)) then
    throw s!"{kernel.name}: every input is zero, so the race check cannot see a race"
  let forward ← evalKernel kernel id memory
  let reverse ← evalKernel kernel List.reverse memory
  for array in kernel.buffers do
    if bufferWords kernel forward array.name != bufferWords kernel reverse array.name then
      throw s!"{kernel.name}: race, buffer {array.name} depends on lane order"
  return forward

/-! ## Inputs and hashes, identical in Lean, the Vulkan host and the C harness -/

def generate (key index : UInt32) : UInt32 :=
  ((index + key * (0x9E3779B9 : UInt32)) * (2654435761 : UInt32)) ^^^ ((index * (key + (1 : UInt32))) >>> (3 : UInt32))

def fnv1a (words : List UInt32) : UInt64 := Id.run do
  let mut hash : UInt64 := 0xcbf29ce484222325
  for word in words do
    for shift in [0, 8, 16, 24] do
      hash := (hash ^^^ ((word >>> shift.toUInt32) &&& 0xff).toUInt64) * 0x100000001b3
  return hash

def hex64 (value : UInt64) : String :=
  let digits := String.ofList (Nat.toDigits 16 value.toNat)
  "".pushn '0' (16 - digits.length) ++ digits

/-! ## Printers -/

structure Style where
  nameOf : String → String
  /-- A planted printer defect for the reverse control: `^` printed as `|`. -/
  mutateXor : Bool := false

def printExpression (style : Style) : MicroCExpr → String
  | .litInt n => if n < 0 then s!"({n})" else s!"{n}u"
  | .litU32 n => s!"{n.toNat}u"
  | .litBool b => if b then "true" else "false"
  | .varRef name => style.nameOf name
  | .binOp op a b =>
    let operator := if style.mutateXor && op == .bxor then "|" else microCBinOpToString op
    "(" ++ printExpression style a ++ " " ++ operator ++ " " ++ printExpression style b ++ ")"
  | .unaryOp .neg e => "(0u - " ++ printExpression style e ++ ")"
  | .unaryOp .lnot e => "(!" ++ printExpression style e ++ ")"
  | .unaryOp _ e => printExpression style e
  | .powCall base n => "(" ++ " * ".intercalate (List.replicate (max n 1) (printExpression style base)) ++ ")"
  | .arrayAccess base index => printExpression style base ++ "[" ++ printExpression style index ++ "]"

def printStatement (style : Style) : MicroCStmt → String
  | .assign name e => style.nameOf name ++ " = " ++ printExpression style e ++ ";"
  | .store base index value =>
    printExpression style base ++ "[" ++ printExpression style index ++ "] = " ++ printExpression style value ++ ";"
  | .load name base index =>
    style.nameOf name ++ " = " ++ printExpression style base ++ "[" ++ printExpression style index ++ "];"
  | .seq a b => printStatement style a ++ " " ++ printStatement style b
  | .ite c a b =>
    "if (" ++ printExpression style c ++ ") { " ++ printStatement style a ++ " } else { " ++ printStatement style b ++ " }"
  | .while_ c body => "while (" ++ printExpression style c ++ ") { " ++ printStatement style body ++ " }"
  | .skip => ";"
  | .break_ => "break;"
  | .continue_ => "continue;"
  | .return_ _ => "#error \"return in a kernel phase\""
  | .call _ _ _ => "#error \"call in a kernel phase\""

def slangHeader : String :=
  "// Generated by microc_kernel_emit from Trust-Lean MicroC (V-Sekai-fire/trust-lean 39a6c26). Do not edit.\n"

/-- The Slang print: one compute shader, buffers bound in their listed order, a group barrier between phases. -/
def printSlang (kernel : Kernel) (mutateXor : Bool := false) : String := Id.run do
  let style : Style := { nameOf := id, mutateXor }
  let mut out := slangHeader
  for (array, binding) in kernel.buffers.zip (List.range kernel.buffers.length) do
    out := out ++ s!"[[vk::binding({binding}, 0)]] RWStructuredBuffer<uint> {array.name};\n"
  for array in kernel.shared do
    out := out ++ s!"groupshared uint {array.name}[{array.size}];\n"
  out := out ++ s!"[shader(\"compute\")]\n[numthreads({kernel.lanes}, 1, 1)]\n"
  out := out ++ "void main(uint3 groupThread : SV_GroupThreadID, uint3 groupId : SV_GroupID) {\n"
  out := out ++ "uint laneIndex = groupThread.x;\nuint groupIndex = groupId.x;\n"
  for name in kernel.locals do
    out := out ++ s!"uint {name} = 0u;\n"
  let phases := kernel.phases.map (fun phase => "{ " ++ printStatement style phase ++ " }\n")
  out := out ++ "GroupMemoryBarrierWithGroupSync();\n".intercalate phases
  return out ++ "}\n"

/-- The work-item-loop print: per-lane arrays for the lane variables, one lane loop per phase, groups in order. -/
def printC (kernel : Kernel) : String := Id.run do
  let style : Style := { nameOf := fun name =>
    if name == "laneIndex" || name == "groupIndex" || !kernel.locals.contains name then name
    else name ++ "[laneIndex]" }
  let parameters := ", ".intercalate (kernel.buffers.map (fun a => s!"uint32_t *restrict {a.name}"))
  let mut out := s!"static void {kernel.name}_group(uint32_t groupIndex, {parameters}) \{\n"
  for array in kernel.shared do
    out := out ++ s!"static uint32_t {array.name}[{array.size}];\n"
    out := out ++ s!"for (uint32_t index = 0; index < {array.size}u; index++) \{ {array.name}[index] = 0u; }\n"
  for name in kernel.locals do
    out := out ++ s!"static uint32_t {name}[{kernel.lanes}];\n"
    out := out ++ s!"for (uint32_t index = 0; index < {kernel.lanes}u; index++) \{ {name}[index] = 0u; }\n"
  for phase in kernel.phases do
    out := out ++ s!"for (uint32_t laneIndex = 0; laneIndex < {kernel.lanes}u; laneIndex++) \{ "
      ++ printStatement style phase ++ " }\n"
  out := out ++ "}\n"
  let arguments := ", ".intercalate (kernel.buffers.map (·.name))
  out := out ++ s!"static void {kernel.name}_run({parameters}) \{\n"
  out := out ++ s!"for (uint32_t groupIndex = 0; groupIndex < {kernel.groups}u; groupIndex++) \{ "
    ++ s!"{kernel.name}_group(groupIndex, {arguments}); }\n}\n"
  return out

/-! ## The kernels of the first proof -/

def var (name : String) : MicroCExpr := .varRef name
def word (n : UInt32) : MicroCExpr := .litU32 n
def seqs : List MicroCStmt → MicroCStmt
  | [] => .skip
  | [s] => s
  | s :: rest => .seq s (seqs rest)

/-- c[i] = (a[i] + 3 b[i]) ^ (a[i] >> 5), over 4 groups of 64 lanes. -/
def vectorAdd : Kernel where
  name := "vector_add"
  lanes := 64
  groups := 4
  buffers := [⟨"a", 256⟩, ⟨"b", 256⟩, ⟨"c", 256⟩]
  shared := []
  locals := ["i", "x", "y"]
  phases := [seqs [
    .assign "i" (.binOp .add (.binOp .mul (var "groupIndex") (word 64)) (var "laneIndex")),
    .load "x" (var "a") (var "i"),
    .load "y" (var "b") (var "i"),
    .store (var "c") (var "i")
      (.binOp .bxor (.binOp .add (var "x") (.binOp .mul (var "y") (word 3))) (.binOp .bshr (var "x") (word 5)))]]

/-- A tree over 256 lanes with a combine that is not associative (p * 31 + q), so its value depends on the tree's
shape: one group barrier per level, shared memory between levels. Two groups. -/
def treeSumWith (name : String) (laneTest : UInt32 → MicroCExpr) : Kernel where
  name := name
  lanes := 256
  groups := 2
  buffers := [⟨"input", 512⟩, ⟨"output", 2⟩]
  shared := [⟨"partial", 256⟩]
  locals := ["p", "q"]
  phases :=
    [seqs [.load "p" (var "input") (.binOp .add (.binOp .mul (var "groupIndex") (word 256)) (var "laneIndex")),
           .store (var "partial") (var "laneIndex") (var "p")]] ++
    ([128, 64, 32, 16, 8, 4, 2, 1].map fun (stride : UInt32) =>
      .ite (laneTest stride)
        (seqs [.load "p" (var "partial") (var "laneIndex"),
               .load "q" (var "partial") (.binOp .add (var "laneIndex") (word stride)),
               .store (var "partial") (var "laneIndex") (.binOp .add (.binOp .mul (var "p") (word 31)) (var "q"))])
        .skip) ++
    [.ite (.binOp .eqOp (var "laneIndex") (word 0))
      (seqs [.load "p" (var "partial") (word 0), .store (var "output") (var "groupIndex") (var "p")]) .skip]

def racyLoad : MicroCStmt :=
  seqs [.load "p" (var "input") (var "laneIndex"), .store (var "partial") (var "laneIndex") (var "p")]

def racyNeighbour : MicroCStmt :=
  seqs [.load "p" (var "partial") (.binOp .band (.binOp .add (var "laneIndex") (word 1)) (word 255)),
    .store (var "partial") (var "laneIndex") (.binOp .add (var "p") (word 1))]

def racyStore : MicroCStmt :=
  seqs [.load "p" (var "partial") (var "laneIndex"), .store (var "output") (var "laneIndex") (var "p")]

def treeSum : Kernel := treeSumWith "tree_sum" fun stride => .binOp .ltOp (var "laneIndex") (word stride)

/-- Control: `laneIndex <= stride`, an off-by-one. Under lockstep it computes the same bytes as `treeSum`, because
every extra lane writes a cell its own phase reads before the write, so no byte comparison can see it; it is a race,
and `evalKernel` must refuse it. -/
def treeSumLessEqual : Kernel :=
  treeSumWith "tree_sum_less_equal" fun stride => .unaryOp .lnot (.binOp .ltOp (word stride) (var "laneIndex"))

/-- Control: each lane reads its neighbour's cell in the phase the neighbour writes it. -/
def racy : Kernel where
  name := "racy"
  lanes := 256
  groups := 1
  buffers := [⟨"input", 256⟩, ⟨"output", 256⟩]
  shared := [⟨"partial", 256⟩]
  locals := ["p"]
  phases := [racyLoad, racyNeighbour, racyStore]

/-- Control: a shift by 32 has no meaning in MicroC's UInt32 semantics. -/
def shiftBy32 : Kernel where
  name := "shift_by_32"
  lanes := 64
  groups := 1
  buffers := [⟨"a", 64⟩, ⟨"c", 64⟩]
  shared := []
  locals := ["x"]
  phases := [seqs [.load "x" (var "a") (var "laneIndex"),
    .store (var "c") (var "laneIndex") (.binOp .bshl (var "x") (word 32))]]

/-- Buffer contents before a dispatch: input buffers by `generate key`, the rest zero. -/
def inputs : List (String × String × Nat) :=
  [("vector_add", "a", 0), ("vector_add", "b", 1), ("tree_sum", "input", 2), ("tree_sum_less_equal", "input", 2),
   ("racy", "input", 3),
   ("shift_by_32", "a", 4)]

def initialMemory (kernel : Kernel) : Mem := Id.run do
  let mut memory : Mem := {}
  for array in kernel.buffers do
    let key := (inputs.find? (fun (k, b, _) => k == kernel.name && b == array.name)).map (·.2.2)
    for index in List.range array.size do
      let value := match key with
        | some key => (generate key.toUInt32 index.toUInt32).toNat
        | none => 0
      memory := memory.insert (cell array.name index) (.int value)
  return memory

end MicroCKernel
