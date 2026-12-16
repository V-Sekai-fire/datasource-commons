-- SPDX-License-Identifier: Apache-2.0
import Feed.Shrub
/-!
# The growth frontier of the feeds

Frontier learning on the order of growth. A level is an input family of the lexer or the grouping; a problem is one
generated source per size in `sizes`, each run in one piece. Its steps, heap words and the runtime's wall time are
fitted as `c * n^e` over the sizes. Success, fixed before the run: every size gives the C++ reader's answer, and all
three exponents are at most `limit` (wall time joined steps and heap after the runtime's linear table lookup made
time grow as the square of the input while steps and heap stayed linear). Each level also runs the planted lanes,
which must fail: the same step relation fed as a list (a call given the rest of the input), and, when given, a
planted runtime (the build from before the call trie).
-/
namespace Feed

def limit : Float := 1.2
def sizes : List Nat := [128, 256, 512, 1024]

/-- The sizes of a run: `sizes`, or the comma-separated list in `VSREL_GROWTH_SIZES` (a frontier's next level, such as
    512,1024,2048,4096). -/
def runSizes : IO (List Nat) := do
  match ← IO.getEnv "VSREL_GROWTH_SIZES" with
  | some s => pure ((s.splitOn ",").filterMap (·.trimAscii.toString.toNat?))
  | none => pure sizes

/-- The planted defect: one item a call, down a list. -/
def planted : String := "
relation lex_list(cs, s, s2, evs):
  conde
  | cs == []
    s2 == s
    evs == []
  | fresh (c, r, s1, ev, more):
      [c, & r] == cs
      lex_feed(c, s, s1, ev)
      evs == [ev, & more]
      lex_list(r, s1, s2, more)

relation group_list(ts, st, st2, evs):
  conde
  | ts == []
    st2 == st
    evs == []
  | fresh (t, r, s1, ev, more):
      [t, & r] == ts
      group_feed(t, st, s1, ev)
      evs == [ev, & more]
      group_list(r, s1, st2, more)
"

/-- A 64-bit linear congruential generator: seeds give the same sources everywhere. -/
def nextRand (s : Nat) : Nat := (s * 6364136223846793005 + 1442695040888963407) % 18446744073709551616

def pick (s : Nat) (xs : Array String) : Nat × String :=
  let s := nextRand s
  (s, xs[(s / 65536) % xs.size]!)

def words : Array String := #["relation", "fresh", "conde", "run", "x", "q", "abc", "n42", "k_1", "value"]

/-- A source of about `n` characters (the lexer) or `n` tokens (the grouping) from a level. -/
def gen (level : String) (seed n : Nat) : String := Id.run do
  let mut s := seed * 7919 + n
  let mut out := ""
  let mut count := 0
  while count < n do
    match level with
    | "words" =>
      let (s1, w) := pick s (words ++ #["12", "3.5", "-7"]); let (s2, sp) := pick s1 #[" ", " ", "\n"]
      s := s2; out := out ++ w ++ sp; count := out.length
    | "string" =>
      let (s1, c) := pick s #["a", "b", " ", "\\\"", "\\\\", "z"]
      s := s1; out := out ++ c; count := out.length + 3
      if count ≥ n then out := "\"" ++ out ++ "\"\n"
    | "operators" =>
      let (s1, w) := pick s #["+", "==", "->", "-1", "- 2", ":", "|", "<=", "//c\n", "a/b", "x-y", ". ", "&"]
      s := s1; out := out ++ w ++ " "; count := out.length
    | "code" =>
      let (s1, w) := pick s #["f(a, b)", "[x, & y]", "g: h", "{k}", "n == add(n, 1)", "\"s\""]
      let (s2, sp) := pick s1 #[" ", "\n"]
      s := s2; out := out ++ w ++ sp; count := out.length
    | "flat" =>
      let (s1, k) := pick s #["1", "2", "3", "4", "5"]
      let mut line := #[]
      let mut s' := s1
      for _ in [0:k.toNat!] do
        let (s2, w) := pick s' words
        s' := s2; line := line.push w
      s := s'; out := out ++ " ".intercalate line.toList ++ "\n"; count := count + line.size
    | "nested" =>
      let (s1, d) := pick s #["1", "2", "3", "4", "5", "6"]
      let d := d.toNat!
      s := s1; out := out ++ "f" ++ String.join (List.replicate d "(g, ") ++ "x" ++ String.join (List.replicate d ")") ++ "\n"
      count := count + 4 * d + 2
    | "blocks" =>
      let (s1, k) := pick s #["1", "2", "3", "4"]
      let k := k.toNat!
      s := s1
      out := out ++ "relation r(a, b):\n"
      for i in [0:k] do
        out := out ++ String.join (List.replicate (i + 1) "  ") ++ "fresh (x):\n"
      out := out ++ String.join (List.replicate (k + 1) "  ") ++ "x == a\n"
      count := count + 12 + 4 * k
    | _ =>
      let (s1, k) := pick s #["1", "2", "3", "4"]
      s := s1
      out := out ++ "conde\n"
      for _ in [0:k.toNat!] do
        let (s2, w) := pick s words
        s := s2; out := out ++ "| a == " ++ w ++ "\n  b == c\n"
        count := count + 7
      count := count + 1
  return out

def slope (ns ys : List Float) : Float :=
  let xs := ns.map Float.log
  let ls := ys.map Float.log
  let mx := xs.foldl (· + ·) 0 / xs.length.toFloat
  let my := ls.foldl (· + ·) 0 / ls.length.toFloat
  let num := (xs.zip ls).foldl (fun a (x, y) => a + (x - mx) * (y - my)) 0
  let den := xs.foldl (fun a x => a + (x - mx) * (x - mx)) 0
  num / den

/-- One problem: (success, step exponent, heap exponent); a wrong or missing answer at any size fails it. -/
def problem (t : Tools) (stage level : String) (list : Bool) (seed : Nat) : IO (Bool × Float × Float × Float) := do
  IO.FS.createDirAll (t.build ++ "/feed")
  let src := t.build ++ "/feed/src.vsrel"
  let mut ns := #[]
  let mut steps := #[]
  let mut heaps := #[]
  let mut times := #[]
  for n in (← runSizes) do
    IO.FS.writeFile src (gen level seed n)
    let (items, start, rel, lrel) ←
      if stage == "lex" then pure (charItems (← IO.FS.readBinFile src), lexStart, "lex_feed", "lex_list")
      else pure (tokenItems (← cppText t "--tokens" src), groupStart, "group_feed", "group_list")
    let arg := if list then "[" ++ ", ".intercalate items.toList ++ "]" else balanced items 0 items.size
    let goal := s!"  fresh (st, evs):\n    {if list then lrel else rel}({arg}, {start}, st, evs)\n    q == [st, evs]\n"
    let (line, st, hp, us) ← runGoal t planted goal
    let evs ← match readSx line with
      | .list #[_, evs] =>
        pure (if list then (match evs with | .list xs => xs.foldl (fun a e => match e with | .list ys => a ++ ys | _ => a) #[] | _ => #[])
          else flat evs items.size)
      | _ => pure #[]
    let mut ok := false
    if stage == "lex" then
      ok := tokensText evs ++ "\n" == (← cppText t "--tokens" src)
    else
      ok := treeText evs ++ "\n" == (← cppText t "--shrubbery" src)
    if !ok || st == 0 then
      IO.eprintln s!"{stage} {level} {if list then "list" else "tree"} seed {seed} n {n}: {if line.startsWith "(" then "a different answer" else if line.isEmpty then "no answer" else line}"
      return (false, 0.0 / 0.0, 0.0 / 0.0, 0.0 / 0.0)
    ns := ns.push items.size.toFloat
    steps := steps.push st.toFloat
    heaps := heaps.push hp.toFloat
    times := times.push (max us 1).toFloat
  let es := slope ns.toList steps.toList
  let eh := slope ns.toList heaps.toList
  let et := slope ns.toList times.toList
  return (es ≤ limit && eh ≤ limit && et ≤ limit, es, eh, et)

def growth (t : Tools) (seeds : Nat) (plantedNative : String) : IO UInt32 := do
  IO.println "| stage | level | player | success | regret | step exponent | heap exponent | time exponent |"
  IO.println "|---|---|---|---|---|---|---|---|"
  let levels := [("lex", "words"), ("lex", "string"), ("lex", "operators"), ("lex", "code"),
    ("group", "flat"), ("group", "nested"), ("group", "blocks"), ("group", "alts")]
  -- (name, tools, fed as a list, planted)
  let players := [("tree", t, false, false), ("list (planted)", t, true, true)] ++
    (if plantedNative.isEmpty then [] else [("tree on the planted runtime", { t with native := plantedNative }, false, true)])
  let mut fail := false
  let mut frontier := 0
  let mut total := 0
  let mut cells := 0
  for (stage, level) in levels do
    for (name, pt, list, isPlant) in players do
      let mut rs := #[]
      for seed in [0:seeds] do
        rs := rs.push (← problem pt stage level list seed)
      let ok := (rs.filter (·.1)).size
      let regret := (if ok ≥ 1 then 1.0 else 0.0) - ok.toFloat / seeds.toFloat
      let fin := rs.filter fun r => !r.2.1.isNaN
      let mean (f : Bool × Float × Float × Float → Float) : Float :=
        if fin.isEmpty then 0.0 / 0.0 else (fin.map f).foldl (· + ·) 0 / fin.size.toFloat
      IO.println s!"| {stage} | {level} | {name} | {ok}/{seeds} | {regret} | {mean (·.2.1)} | {mean (·.2.2.1)} | {mean (·.2.2.2)} |"
      if !isPlant then
        total := total + ok
        cells := cells + 1
        if regret > 0.0 then frontier := frontier + 1
      -- a player must succeed on every seed; a planted lane must fail on every seed
      if (!isPlant && ok != seeds) || (isPlant && ok != 0) then fail := true
  IO.println s!"\nfrontier success: {total}/{cells * seeds}; frontier cells (regret > 0): {frontier}"
  return if fail then 1 else 0

end Feed

namespace Feed

/-- Steps and heap words of the tree player at each size of one level and seed. -/
def cost (t : Tools) (stage level : String) (seed : Nat) : IO Unit := do
  IO.FS.createDirAll (t.build ++ "/feed")
  let src := t.build ++ "/feed/src.vsrel"
  for n in (← runSizes) do
    IO.FS.writeFile src (gen level seed n)
    let (items, start, rel) ←
      if stage == "lex" then pure (charItems (← IO.FS.readBinFile src), lexStart, "lex_feed")
      else pure (tokenItems (← cppText t "--tokens" src), groupStart, "group_feed")
    let goal := s!"  fresh (st, evs):\n    {rel}({balanced items 0 items.size}, {start}, st, evs)\n    q == [st, evs]\n"
    let (line, st, hp, us) ← runGoal t "" goal
    let ok := line.startsWith "("
    IO.println s!"{stage} {level} n {items.size}: steps {st} ({st / items.size}/item) heap {hp} ({hp / items.size}/item) time {us} us{if ok then "" else " " ++ line}"

end Feed
