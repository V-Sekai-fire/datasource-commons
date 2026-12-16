import Hidama.System.Sim
import Plausible
/-!
# hidama — the Hidama-side Plausible driver for the system witnesses

Plausible decides here. The vendored `PlausibleWitnessDag.resolve` discards its `certify` result,
so the system witnesses call `Testable.checkIO` themselves, with the seed fixed at `0x5EED`, and the
verdict is the outcome: a property holds, or Plausible returns a counterexample it has shrunk, or it
gave up (a failure). The counterexample comes back as text; `Sched` and `OpSched` print as tokens
that parse back, so the executable replays what Plausible found instead of trusting the text.

Schedules shrink by removing chunks (halves down to single steps), then by delivering the oldest
event instead of a later one. A shrunk schedule from which no single step can be removed is
1-minimal.

A system node has four checks, all mandatory: gold, invariant, planted-false controls (at least one)
and seeded fuzz. The DAG runner runs a node only after its dependencies are green.
-/
namespace Hidama.System

open Plausible
open Hidama.IslandLease (Record Op)

/-! ## Parsing the tokens a counterexample prints as -/

def parseCall (token : String) : Option (String × List String) :=
  match token.splitOn "(" with
  | [name, rest] =>
    match rest.splitOn ")" with
    | [inner, ""] => some (name, inner.splitOn ",")
    | _ => none
  | _ => none

def parseBracketed (text : String) : Option (List String) :=
  match text.splitOn "[" with
  | [_, rest] =>
    match rest.splitOn "]" with
    | [inner, _] => some ((inner.splitOn " ").filter (· ≠ ""))
    | _ => none
  | _ => none

def nodeLetter (index : Nat) : String := (Char.ofNat (65 + index)).toString

def parseNode (text : String) : Option Nat :=
  match text.toList with
  | [letter] => if letter.isUpper then some (letter.toNat - 65) else none
  | _ => none

def parseNumbers (args : List String) : Option (List Nat) := args.mapM String.toNat?

/-! ## Fault schedules -/

structure Sched where
  steps : List Step
  deriving DecidableEq, Inhabited

def renderStep : Step → String
  | .tick node => s!"tick({nodeLetter node})"
  | .deliver index => s!"deliver({index})"
  | .drop index => s!"drop({index})"
  | .crash node => s!"crash({nodeLetter node})"
  | .recover node => s!"recover({nodeLetter node})"
  | .cut node => s!"cut({nodeLetter node})"
  | .heal node => s!"heal({nodeLetter node})"
  | .unknown index true => s!"unknown({index},applied)"
  | .unknown index false => s!"unknown({index},lost)"
  | .release node => s!"release({nodeLetter node})"
  | .input client => s!"input({client})"
  | .grab entity => s!"grab({entity})"
  | .push entity => s!"push({entity})"

def parseStep (token : String) : Option Step := do
  let (name, args) ← parseCall token
  match name, args with
  | "tick", [node] => (parseNode node).map .tick
  | "deliver", [index] => index.toNat?.map .deliver
  | "drop", [index] => index.toNat?.map .drop
  | "crash", [node] => (parseNode node).map .crash
  | "recover", [node] => (parseNode node).map .recover
  | "cut", [node] => (parseNode node).map .cut
  | "heal", [node] => (parseNode node).map .heal
  | "unknown", [index, "applied"] => index.toNat?.map (.unknown · true)
  | "unknown", [index, "lost"] => index.toNat?.map (.unknown · false)
  | "release", [node] => (parseNode node).map .release
  | "input", [client] => client.toNat?.map .input
  | "grab", [entity] => entity.toNat?.map .grab
  | "push", [entity] => entity.toNat?.map .push
  | _, _ => none

def Sched.render (s : Sched) : String := "[" ++ " ".intercalate (s.steps.map renderStep) ++ "]"

def Sched.parse (text : String) : Option Sched := do
  let tokens ← parseBracketed text
  pure { steps := ← tokens.mapM parseStep }

instance : Repr Sched where
  reprPrec s _ := .text s.render

def chunkSizes (length : Nat) : List Nat :=
  ((((List.range 16).map fun i => length / 2 ^ (i + 1)) ++ [1]).filter (0 < ·)).eraseDups

/-- Every way to cut one chunk out, largest chunks first; the size-1 cuts make a fixpoint 1-minimal. -/
def chunkRemovals {α : Type} (items : List α) : List (List α) :=
  (chunkSizes items.length).flatMap fun size =>
    (List.range ((items.length + size - 1) / size)).map fun i =>
      items.take (i * size) ++ items.drop ((i + 1) * size)

def stepSimplifications (steps : List Step) : List (List Step) :=
  (List.range steps.length).filterMap fun i =>
    match (steps[i]? : Option Step) with
    | some (.deliver (_ + 1)) => some (steps.set i (.deliver 0))
    | some (.drop (_ + 1)) => some (steps.set i (.drop 0))
    | some (.unknown (_ + 1) applied) => some (steps.set i (.unknown 0 applied))
    | _ => none

instance : Shrinkable Sched where
  shrink s := (chunkRemovals s.steps ++ stepSimplifications s.steps).map ({ steps := · })

def drawBelow (bound : Nat) : Gen Nat := do
  let drawn ← Gen.choose Nat 0 (bound - 1) (by omega)
  pure drawn.val

/-- A step drawn from a weight table, as the seeded corpus draws it. -/
def stepGenFrom (kinds : List (Nat × (Nat → Step))) : Gen Step := do
  let roll ← drawBelow (kinds.map (·.1)).sum
  let argument ← drawBelow 16
  pure (pickStep roll argument kinds)

def stepGen : Gen Step := stepGenFrom stepKinds

instance : Arbitrary Sched where
  arbitrary := do pure { steps := ← Gen.listOf stepGen }

/-! ## Lease op schedules (the gold differential) -/

structure OpSched where
  start : Record
  ops   : List Op
  deriving DecidableEq

/-- Draw bounds: the start record (owner, epoch, expiry, tick), then each op
    (aim, kind, me, other, epoch, prevTick, now, ttl). -/
def recordDrawBounds : List Nat := [4, 4, 9, 4]
def opDrawBounds : List Nat := [4, 11, 4, 4, 5, 5, 11, 4]
def maximumOps : Nat := 12

def recordOfDraws (draws : List Nat) : Record :=
  match (draws.zip recordDrawBounds).map fun (draw, bound) => draw % bound with
  | [owner, epoch, expiry, tick] => { lease := { island := 0, owner, epoch, expiry }, tick }
  | _ => { lease := { island := 0, owner := 0, epoch := 0, expiry := 0 }, tick := 0 }

/-- One op from its draws. Three draws in four aim at the current holder (owner, epoch, tick), so
    owner writes land and the fence is exercised from both sides; a takeover by `other` aims at the
    holder the same way. -/
def opOfDraws (r : Record) (draws : List Nat) : Op :=
  match (draws.zip opDrawBounds).map fun (draw, bound) => draw % bound with
  | [aim, kind, me, other, epoch, prevTick, now, ttl] =>
    let aimed := aim != 3
    let me := if aimed then r.lease.owner else me
    let epoch := if aimed then r.lease.epoch else epoch
    let prevTick := if aimed then r.tick else prevTick
    match kind with
    | 0 | 1 => .claim other now ttl
    | 2 => .renew me epoch now ttl
    | 3 => .transfer me other epoch now ttl
    | 4 | 5 | 6 | 7 => .commit me epoch prevTick now ttl
    | 8 | 9 => .release me epoch
    | _ => .takeover other me epoch prevTick now ttl
  | _ => .claim 0 0 0

def opSchedOfDraws (startDraws : List Nat) (opDraws : List (List Nat)) : OpSched :=
  let start := recordOfDraws startDraws
  let (_, ops) := opDraws.foldl (fun (state : Record × List Op) draws =>
    let op := opOfDraws state.1 draws
    (IslandLease.applyOp state.1 op, state.2 ++ [op])) (start, [])
  { start, ops }

def renderOp : Op → String
  | .claim me now ttl => s!"claim({me},{now},{ttl})"
  | .renew me e now ttl => s!"renew({me},{e},{now},{ttl})"
  | .transfer frm dst e now ttl => s!"transfer({frm},{dst},{e},{now},{ttl})"
  | .commit me e prevTick now ttl => s!"commit({me},{e},{prevTick},{now},{ttl})"
  | .release me e => s!"release({me},{e})"
  | .takeover me o e t now ttl => s!"takeover({me},{o},{e},{t},{now},{ttl})"

def parseOp (token : String) : Option Op := do
  let (name, args) ← parseCall token
  match name, ← parseNumbers args with
  | "claim", [me, now, ttl] => some (.claim me now ttl)
  | "renew", [me, e, now, ttl] => some (.renew me e now ttl)
  | "transfer", [frm, dst, e, now, ttl] => some (.transfer frm dst e now ttl)
  | "commit", [me, e, prevTick, now, ttl] => some (.commit me e prevTick now ttl)
  | "release", [me, e] => some (.release me e)
  | "takeover", [me, o, e, t, now, ttl] => some (.takeover me o e t now ttl)
  | _, _ => none

def OpSched.render (s : OpSched) : String :=
  let start := s!"from({s.start.lease.owner},{s.start.lease.epoch},{s.start.lease.expiry},{s.start.tick})"
  "[" ++ " ".intercalate (start :: s.ops.map renderOp) ++ "]"

def OpSched.parse (text : String) : Option OpSched := do
  match ← parseBracketed text with
  | first :: rest =>
    let (name, args) ← parseCall first
    match name, ← parseNumbers args with
    | "from", [owner, epoch, expiry, tick] =>
      pure { start := { lease := { island := 0, owner, epoch, expiry }, tick }, ops := ← rest.mapM parseOp }
    | _, _ => none
  | [] => none

instance : Repr OpSched where
  reprPrec s _ := .text s.render

instance : Shrinkable OpSched where
  shrink s := (chunkRemovals s.ops).map ({ s with ops := · })

instance : Arbitrary OpSched where
  arbitrary := do
    let startDraws ← recordDrawBounds.mapM drawBelow
    let size ← Gen.getSize
    let count ← drawBelow (min size maximumOps + 1)
    let opDraws ← (List.range count).mapM fun _ => opDrawBounds.mapM drawBelow
    pure (opSchedOfDraws startDraws opDraws)

def seededOpSched (seed : UInt64) : OpSched :=
  let draws := lcgDraws (1 + recordDrawBounds.length + maximumOps * opDrawBounds.length) seed
  let count := draws.headD 0 % (maximumOps + 1)
  let startDraws := (draws.drop 1).take recordDrawBounds.length
  let opDraws := (List.range count).map fun i =>
    (draws.drop (1 + recordDrawBounds.length + opDrawBounds.length * i)).take opDrawBounds.length
  opSchedOfDraws startDraws opDraws

/-! ## Plausible verdicts -/

def plausibleSeed : Nat := 0x5EED

inductive Verdict where
  | holds
  | counterexample (shown : String) (shrinks : Nat)
  | gaveUp (discarded : Nat)

def Verdict.describe : Verdict → String
  | .holds => "holds"
  | .counterexample shown shrinks => s!"counterexample after {shrinks} shrinks: {shown}"
  | .gaveUp discarded => s!"gave up after {discarded} discarded"

/-- `property` for every generated value, decided by Plausible at the fixed seed. -/
def checkSeeded {α : Type} [Repr α] [Shrinkable α] [Arbitrary α] (numInst maxSize : Nat)
    (property : α → Bool) : IO Verdict := do
  let config : Configuration := { numInst, maxSize, randomSeed := some plausibleSeed, quiet := true }
  match ← Testable.checkIO (NamedBinder "schedule" (∀ x : α, property x = true)) config with
  | .success _ => pure .holds
  | .gaveUp discarded => pure (.gaveUp discarded)
  | .failure _ shown shrinks =>
    let printed := shown.findSome? fun line =>
      match line.splitOn "schedule := " with
      | ["", value] => some value
      | _ => none
    pure (.counterexample (printed.getD (toString shown)) shrinks)

/-- A property that must hold: Plausible must say so, and the seeded corpus must agree. A corpus
    violation that Plausible missed is a failure too. -/
def expectHolds (verdict : Verdict) (corpusViolations : Nat) (corpusSize : Nat) : IO String :=
  match verdict, corpusViolations with
  | .holds, 0 => pure s!"Plausible holds; seeded corpus clean ({corpusSize})"
  | .holds, found => throw <| IO.userError
      s!"the seeded corpus found {found} violations that Plausible missed"
  | other, _ => throw <| IO.userError other.describe

/-- A planted-false control: Plausible must return a counterexample, and it must parse back. -/
def expectCounterexample {α : Type} (verdict : Verdict) (parse : String → Option α) :
    IO (α × String × Nat) :=
  match verdict with
  | .counterexample shown shrinks =>
    match parse shown with
    | some value => pure (value, shown, shrinks)
    | none => throw <| IO.userError s!"counterexample does not parse back: {shown}"
  | other => throw <| IO.userError s!"the planted-false control was not caught: {other.describe}"

/-! ## The witness DAG -/

structure Check where
  label : String
  run   : IO String

structure SysNode where
  name      : String
  deps      : List String
  gold      : Check
  invariant : Check
  controls  : List Check
  fuzz      : Check

/-- Wall time since `started` (from `IO.monoMsNow`), for the step's time budget. -/
def secondsSince (started : Nat) : IO String := do
  let elapsed := (← IO.monoMsNow) - started
  pure s!"{elapsed / 1000}.{elapsed % 1000 / 100} s"

/-- The peak resident set from `/proc/self/status` (Linux), for the step's memory budget. -/
def peakMemory : IO String := do
  try
    let status ← IO.FS.readFile "/proc/self/status"
    match (status.splitOn "\n").find? (·.startsWith "VmHWM:") with
    | some line => pure (line.replace "VmHWM:" "").trimAscii.toString
    | none => pure "unknown"
  catch _ => pure "unknown"

def runCheck (check : Check) : IO Bool := do
  let started ← IO.monoMsNow
  try
    let detail ← check.run
    IO.println s!"  ok    {check.label}: {detail} [{← secondsSince started}]"
    pure true
  catch error =>
    IO.println s!"  FAIL  {check.label}: {error} [{← secondsSince started}]"
    pure false

def runNode (node : SysNode) : IO Bool := do
  if node.controls.isEmpty then
    IO.println s!"  FAIL  {node.name} has no planted-false control"
    return false
  let mut green := true
  for check in [node.gold, node.invariant] ++ node.controls ++ [node.fuzz] do
    unless ← runCheck check do green := false
  return green

/-- Topological order is the list order; a node runs only when all its dependencies are green. -/
def runDag (nodes : List SysNode) : IO Bool := do
  let mut green : List String := []
  let mut allGreen := true
  for node in nodes do
    IO.println s!"node {node.name}"
    if node.deps.all green.contains then
      if ← runNode node then green := green ++ [node.name] else allGreen := false
    else
      IO.println s!"  SKIP  dependencies not green: {node.deps}"
      allGreen := false
  return allGreen

end Hidama.System
