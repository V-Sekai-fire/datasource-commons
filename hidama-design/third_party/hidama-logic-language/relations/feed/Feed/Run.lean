-- SPDX-License-Identifier: Apache-2.0
import Feed.Sx
/-!
# Running a feed relation in pieces

A feed relation (`lex_feed`, `group_feed`) reads its items as a balanced tree, `[#'pair, left, right]` over two
halves, so each tabled call's terms stay small. A long input goes in pieces of `piece` items, one run each on the
native runtime, with the state carried from one run to the next; the events of the runs, in order, are the output.
-/
namespace Feed

structure Tools where
  build : String
  lib : String
  /-- The runtime to run, when not the build's `vkr_native` (a planted build). -/
  native : String := ""

/-- The items `ls[lo:hi]` as a feed's tree. -/
partial def balanced (ls : Array String) (lo hi : Nat) : String :=
  if hi - lo == 1 then ls[lo]!
  else
    let m := lo + (hi - lo) / 2
    s!"[#'pair, {balanced ls lo m}, {balanced ls m hi}]"

/-- The events of a tree of `n` items in order, from the feed's events tree of the same shape. -/
partial def flat (evs : Sx) (n : Nat) : Array Sx :=
  match evs with
  | .list xs =>
    if n == 1 then xs
    else
      let h := n / 2
      flat xs[0]! h ++ flat xs[1]! (n - h)
  | _ => #[]

/-- A field of the runtime's `vkr_stats steps S heap_words H` line. -/
def statField (err field : String) : Nat :=
  match (err.splitOn "\n").filter (·.startsWith "vkr_stats") |>.getLast? with
  | some l =>
    let ws := (l.splitOn " ").toArray
    match ws.findIdx? (· == field) with
    | some i => (ws[i + 1]?.getD "0").toNat!
    | none => 0
  | none => 0

def run (cmd : String) (args : Array String) : IO IO.Process.Output :=
  IO.Process.output { cmd, args }

/-- One run of `goal` (a vsrel goal binding `q`) after the library: its first answer line, steps, heap and the
    runtime's wall time in microseconds. -/
def runGoal (t : Tools) (extra goal : String) : IO (String × Nat × Nat × Nat) := do
  let dir := t.build ++ "/feed"
  IO.FS.createDirAll dir
  let base := dir ++ "/p"
  IO.FS.writeFile (base ++ ".vsrel") (t.lib ++ extra ++ "\nrun 1 (q):\n" ++ goal)
  let c1 ← run (t.build ++ "/vsrel_to_json") #[base ++ ".vsrel", base ++ ".json"]
  if c1.exitCode != 0 then throw <| IO.userError s!"vsrel_to_json: {c1.stderr}"
  let c2 ← run (t.build ++ "/vkrc") #[base ++ ".json", base ++ ".vkr"]
  if c2.exitCode != 0 then throw <| IO.userError s!"vkrc: {c2.stderr}"
  let t0 ← IO.monoNanosNow
  let k ← run (if t.native.isEmpty then t.build ++ "/vkr_native" else t.native) #[base ++ ".vkr", "--stats"]
  let t1 ← IO.monoNanosNow
  return ((k.stdout.splitOn "\n").headD "" |>.trimAscii |>.toString, statField k.stderr "steps",
    statField k.stderr "heap_words", (t1 - t0) / 1000)

/-- The events of `rel` over `items` from `state`, `piece` items a run; the final state. -/
def feed (t : Tools) (rel : String) (items : Array String) (state : String) (piece : Nat) :
    IO (Array Sx × String) := do
  let mut state := state
  let mut events : Array Sx := #[]
  let mut lo := 0
  while lo < items.size do
    let hi := min items.size (lo + piece)
    let goal := s!"  fresh (st, evs):\n    {rel}({balanced items lo hi}, {state}, st, evs)\n    q == [st, evs]\n"
    let (line, _, _, _) ← runGoal t "" goal
    match readSx line with
    | .list #[st, evs] =>
      state := st.vsrel
      events := events ++ flat evs (hi - lo)
    | _ => throw <| IO.userError s!"{rel}: items {lo}..{hi}: {if line.isEmpty then "no answer" else line}"
    lo := hi
  return (events, state)

end Feed
