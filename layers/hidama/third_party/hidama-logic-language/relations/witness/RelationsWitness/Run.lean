-- SPDX-License-Identifier: Apache-2.0
import RelationsWitness.Gen
/-!
# Running a program through both pipelines

The text goes through `vsrel_to_json` and `vkrc` once; the JSON is then run by the kernel (`vkr_native`, the
Lean -> Slang -> C++ search) natively and as the RISC-V guest on FlowRV. Each run is timed, its peak resident memory taken from
`/usr/bin/time`, and the kernel's steps and heap from its `--stats` line. A run past the time limit is unfinished.
-/
namespace RelationsWitness

structure Tools where
  build : String := ""
  kernel : String := ""
  vkrc : String := ""
  timeoutS : Nat := 20
  deriving Inhabited

def Tools.kernelPath (t : Tools) : String := if t.kernel.isEmpty then t.build ++ "/vkr_native" else t.kernel
def Tools.vkrcPath (t : Tools) : String := if t.vkrc.isEmpty then t.build ++ "/vkrc" else t.vkrc

structure Run where
  rejected : Bool := false
  finished : Bool := false
  same : Bool := false
  limit : Bool := false
  kernelMs : Nat := 0
  refMs : Nat := 0
  kernelKb : Nat := 0
  refKb : Nat := 0
  steps : Nat := 0
  heapWords : Nat := 0
  kernelOut : String := ""
  refOut : String := ""
  deriving Inhabited

structure Proc where
  done : Bool
  code : UInt32
  ms : Nat
  kb : Nat
  out : String
  err : String

def lastNum (err key : String) : Nat :=
  let ls := (err.splitOn "\n").filter (·.startsWith key)
  match ls.getLast? with
  | some l => ((l.drop key.length).trimLeft.takeWhile Char.isDigit).toNat!
  | none => 0

/-- A field of the kernel's `vkr_stats steps S heap_words H` line. -/
def statField (err field : String) : Nat :=
  match (err.splitOn "\n").filter (·.startsWith "vkr_stats") |>.getLast? with
  | some l =>
    let ws := (l.splitOn " ").toArray
    match ws.findIdx? (· == field) with
    | some i => (ws[i + 1]?.getD "0").toNat!
    | none => 0
  | none => 0

def proc (t : Tools) (core : Option Nat) (cmd : String) (args : Array String) : IO Proc := do
  let pin := match core with | some c => #["taskset", "-c", toString c] | none => #[]
  let t0 ← IO.monoMsNow
  let o ← IO.Process.output { cmd := "timeout", args := #[toString t.timeoutS] ++ pin ++ #["/usr/bin/time", "-f", "rss_kb %M", cmd] ++ args }
  let t1 ← IO.monoMsNow
  return { done := o.exitCode != 124, code := o.exitCode, ms := t1 - t0, kb := lastNum o.stderr "rss_kb", out := o.stdout, err := o.stderr }

/-- The output up to its last whole answer, when the kernel's run ended at a resource limit (a `!` line). -/
def wholeAnswers (out : String) : String × Bool :=
  let ls := (out.splitOn "\n").filter (· != "")
  match ls.getLast? with
  | some l =>
    if l.startsWith "!" then
      let kept := (ls.dropLast.reverse.dropWhile (· != "--")).reverse
      ("".intercalate (kept.map (· ++ "\n")), true)
    else (out, false)
  | none => (out, false)

def runText (t : Tools) (core : Option Nat) (name text : String) : IO Run := do
  let dir := t.build ++ "/witness"
  IO.FS.createDirAll dir
  let base := dir ++ "/" ++ name
  IO.FS.writeFile (base ++ ".vsrel") text
  let c1 ← proc t none (t.build ++ "/vsrel_to_json") #[base ++ ".vsrel", base ++ ".json"]
  let c2 ← if c1.code == 0 then proc t none t.vkrcPath #[base ++ ".json", base ++ ".vkr"] else pure c1
  if c1.code != 0 || c2.code != 0 then return { rejected := true }
  let k ← proc t core t.kernelPath #[base ++ ".vkr", "--stats"]
  -- the second pipeline: the same program in the RISC-V guest, on FlowRV
  let _ ← proc t none t.vkrcPath #[base ++ ".json", t.build ++ "/vkr_guest.elf", base ++ ".elf"]
  let r ← proc t core (t.build ++ "/vkr_flowrv") #[base ++ ".elf"]
  -- a kernel that ends without answering (a usage error, a crash) is a broken harness, never a witness
  if k.done && k.code != 0 && !(k.out.splitOn "\n").any (·.startsWith "!") then
    throw <| IO.userError s!"{name}: the kernel exited {k.code} without a result: {k.err}"
  -- both end at a resource limit the same way (a `!` line): compare their whole answers
  let (kout, cut) := wholeAnswers k.out
  let (rout, rcut) := wholeAnswers r.out
  let rout := if r.done && r.code != 0 && !rcut then "FlowRV failed: " ++ r.err else rout
  return { finished := k.done && r.done, same := kout == rout, limit := cut,
           kernelMs := k.ms, refMs := r.ms, kernelKb := k.kb, refKb := r.kb,
           steps := statField k.err "steps", heapWords := statField k.err "heap_words",
           kernelOut := k.out, refOut := r.out }

def runOne (t : Tools) (core : Option Nat) (fam : Family) (size seed : Nat) : IO Run :=
  runText t core s!"{fam.name}_{size}_{seed}" (program fam size seed)

end RelationsWitness
