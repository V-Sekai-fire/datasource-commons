/-
 * GuestRVEmit.lean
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
import GuestRV
open GuestRV TrustLean

/-!
Writes GuestRV's prints and the gold for a case file (host/guestrv_cases.h):

  guestrv_emit <out-dir> <cases.bin>

The gold runs every hart under `evalMicroC_uint64`, one `step` per evaluation: the environment after each step is
copied back into a hash map, which keeps a long run linear. That copy names the cells a step can change: the
scalars, the registers, the vector registers and, after a store, the words it can reach. Before trusting it, the emitter checks it
against one evaluation of the whole `run` loop on the first harts, every scalar, register and memory word.
-/

abbrev Store := Std.HashMap String Value

def readWord (bytes : ByteArray) (offset width : Nat) : Nat :=
  (List.range width).foldl (fun total index => total + (bytes.get! (offset + index)).toNat * 256 ^ index) 0

def pushWord (bytes : ByteArray) (value width : Nat) : ByteArray :=
  (List.range width).foldl (fun out index => out.push ((value / 256 ^ index) % 256).toUInt8) bytes

def number (value : Value) : Nat :=
  match value with
  | .int n => n.toNat
  | .bool b => if b then 1 else 0

def registerKey (index : Nat) : String := s!"x[{index}]"
def memoryKey (index : Nat) : String := s!"mem[{index}]"
def vectorKey (index : Nat) : String := s!"v[{index}]"
/-- Fuel for one step: its longest element loop is 128 iterations (e8, LMUL 8). -/
def stepFuel : Nat := 300

structure Cases where
  bytes : ByteArray
  harts : Nat
  memWords : Nat

def stateOffset (_cases : Cases) (hart word : Nat) : Nat := 24 + (hart * stateWords + word) * 8
def memoryOffset (cases : Cases) (index : Nat) : Nat := 24 + cases.harts * stateWords * 8 + index * 4

def scalarKeys : List String :=
  localNames run ++ stateFields.map (·.1) ++ (List.range 32).map registerKey ++ (List.range 64).map vectorKey

def loadHart (cases : Cases) (hart : Nat) : Store := Id.run do
  let mut store : Store := {}
  for index in List.range 32 do
    store := store.insert (registerKey index) (.int (readWord cases.bytes (stateOffset cases hart index) 8))
  for (name, word) in stateFields do
    store := store.insert name (.int (readWord cases.bytes (stateOffset cases hart word) 8))
  for index in List.range 64 do
    store := store.insert (vectorKey index) (.int (readWord cases.bytes (stateOffset cases hart (vectorStateOffset + index)) 8))
  for name in localNames run do
    store := store.insert name (.int 0)
  let memBase := number (store.getD "memBase" (.int 0))
  for index in List.range cases.memWords do
    store := store.insert (memoryKey (memBase + index))
      (.int (readWord cases.bytes (memoryOffset cases (memBase + index)) 4))
  return store

def environment (store : Store) : MicroCEnv := fun name => store.getD name (.int 0)

def stepOnce (cases : Cases) (store : Store) : Except String Store := do
  match evalMicroC_uint64 stepFuel (environment store) step with
  | some (.normal, after) =>
    let mut store := scalarKeys.foldl (fun s name => s.insert name (after name)) store
    let memBase := number (after "memBase")
    let mut reached : List Nat := []
    if number (after "op") == 0x23 then
      let first := number (after "offset") / 4
      reached := [first, first + 1, first + 2]
    -- A vector store reaches at most vl elements of 8 bytes from x[rs1].
    if number (after "op") == 0x27 then
      let base := (number (after "a") - number (after "guestBase")) % 2 ^ 64
      if base < cases.memWords * 4 then
        reached := (List.range (number (after "vl") * 2 + 3)).map (base / 4 + ·)
    for index in reached do
      if index < cases.memWords then
        store := store.insert (memoryKey (memBase + index)) (after (memoryKey (memBase + index)))
    return store
  | some (outcome, _) => throw s!"a step ended with {repr outcome}"
  | none => throw "a step failed to evaluate (an ill-typed value or a shift of 64 or more)"

def running (store : Store) : Bool :=
  number (store.getD "status" (.int 0)) == 0 &&
    number (store.getD "count" (.int 0)) < number (store.getD "budget" (.int 0))

def runHart (cases : Cases) (store : Store) : Except String Store := do
  let mut store := store
  for _ in List.range (number (store.getD "budget" (.int 0)) + 1) do
    if !running store then break
    store ← stepOnce cases store
  return store

def stateBytes (store : Store) (out : ByteArray) : ByteArray := Id.run do
  let mut out := out
  for index in List.range stateWords do
    let value := if index < 32 then store.getD (registerKey index) (.int 0)
      else if vectorStateOffset ≤ index then store.getD (vectorKey (index - vectorStateOffset)) (.int 0)
      else match stateFields.find? (·.2 == index) with
        | some (name, _) => store.getD name (.int 0)
        | none => .int 0
    out := pushWord out (number value) 8
  return out

def fnv1aBytes (bytes : ByteArray) : UInt64 :=
  bytes.foldl (fun hash byte => (hash ^^^ byte.toUInt64) * 0x100000001b3) 0xcbf29ce484222325

def hex64 (value : UInt64) : String :=
  let digits := String.ofList (Nat.toDigits 16 value.toNat)
  "".pushn '0' (16 - digits.length) ++ digits

/-- The step-wise harness against one evaluation of `run`: every scalar, register and word of the window. -/
def checkHarness (cases : Cases) (hart budget : Nat) : Except String Bool := do
  let start := (loadHart cases hart).insert "budget" (.int budget)
  let stepwise ← runHart cases start
  match evalMicroC_uint64 (budget + stepFuel) (environment start) run with
  | some (.normal, whole) =>
    let memBase := number (start.getD "memBase" (.int 0))
    let keys := scalarKeys ++ (List.range cases.memWords).map (memoryKey ∘ (memBase + ·))
    for key in keys do
      if number (whole key) != number (stepwise.getD key (.int 0)) then
        throw s!"hart {hart}: the step-wise harness and the whole run differ at {key}"
    return number (stepwise.getD "count" (.int 0)) != 0
  | _ => throw s!"hart {hart}: the whole run did not end normally"

/-- What every final hart must satisfy, whatever ran: x0 is zero, the count is within the budget and is the budget
when the hart is still running, and status and cause agree (an ECALL, cause 8, is the only status 1). -/
def invariant (hart : Nat) (store : Store) : Except String Unit := do
  let get (name : String) := number (store.getD name (.int 0))
  if get (registerKey 0) != 0 then throw s!"hart {hart}: x0 is not zero"
  if get "count" > get "budget" then throw s!"hart {hart}: count passed the budget"
  match get "status" with
  | 0 => if get "count" != get "budget" then throw s!"hart {hart}: stopped early without a trap"
  | 1 => if get "cause" != 8 then throw s!"hart {hart}: status 1 with cause {get "cause"}"
  | 2 => if get "cause" == 8 || ![0, 1, 2, 3, 5, 7].contains (get "cause") then
      throw s!"hart {hart}: status 2 with cause {get "cause"}"
  | other => throw s!"hart {hart}: status {other}"

def main (args : List String) : IO UInt32 := do
  let directory := args.headD "out"
  let casesPath := args.getD 1 "cases.bin"
  IO.FS.createDirAll directory
  IO.FS.writeFile s!"{directory}/guestrv.slang" (printSlang)
  IO.FS.writeFile s!"{directory}/guestrv_broken.slang" (printSlang { slang := true, breakShiftRightArithmetic := true })
  IO.FS.writeFile s!"{directory}/guestrv_gen.c" (printC)
  for defect in allDefects do
    IO.FS.writeFile s!"{directory}/guestrv_defect_{defect.name}.c" (printC { slang := false, defect })
  let bytes ← IO.FS.readBinFile casesPath
  if readWord bytes 0 8 != 0x3156525453455547 then
    IO.eprintln s!"FAIL {casesPath} is not a GuestRV case file"
    return 1
  let cases : Cases := { bytes, harts := readWord bytes 8 8, memWords := readWord bytes 16 8 }
  -- The first two harts that run an instruction; a hart whose first instruction traps shows the check nothing.
  let mut checked := 0
  for hart in List.range cases.harts do
    if checked == 2 then break
    match checkHarness cases hart 150 with
    | .ok true =>
      IO.println s!"harness agrees with the whole run on hart {hart}"
      checked := checked + 1
    | .ok false => pure ()
    | .error message =>
      IO.eprintln s!"FAIL {message}"
      return 1
  if checked < min 2 cases.harts then
    IO.eprintln "FAIL the harness check found no hart that runs an instruction"
    return 1
  let mut state := ByteArray.empty
  let mut memory := ByteArray.empty
  let mut statuses : Array Nat := #[0, 0, 0]
  let mut instructions := 0
  for hart in List.range cases.harts do
    match runHart cases (loadHart cases hart) with
    | .ok store =>
      if let .error message := invariant hart store then
        IO.eprintln s!"FAIL invariant: {message}"
        return 1
      state := stateBytes store state
      let memBase := number (store.getD "memBase" (.int 0))
      for index in List.range cases.memWords do
        memory := pushWord memory (number (store.getD (memoryKey (memBase + index)) (.int 0))) 4
      let status := number (store.getD "status" (.int 0))
      statuses := statuses.modify (min status 2) (· + 1)
      instructions := instructions + number (store.getD "count" (.int 0))
    | .error message =>
      IO.eprintln s!"FAIL hart {hart}: {message}"
      return 1
  -- Paths that agree on cases where almost nothing ran have shown nothing.
  if instructions < 8 * cases.harts then
    IO.eprintln s!"FAIL {instructions} instructions over {cases.harts} harts: too few for the comparison to see anything"
    return 1
  IO.FS.writeBinFile s!"{directory}/gold-state.bin" state
  IO.FS.writeBinFile s!"{directory}/gold-mem.bin" memory
  let gold := s!"guestrv state {hex64 (fnv1aBytes state)}\nguestrv mem {hex64 (fnv1aBytes memory)}\n"
  IO.FS.writeFile s!"{directory}/gold.txt" gold
  IO.print gold
  IO.println s!"harts {cases.harts}: {statuses[0]!} at the budget, {statuses[1]!} at an ECALL, {statuses[2]!} faulted; {instructions} instructions"
  return 0
