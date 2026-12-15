-- SPDX-License-Identifier: Apache-2.0
/-!
# Program families

Pure, seeded generators of `.vsrel` programs. A *family* fixes the shape of a program (its relations and the kind
of query); a *size* scales it along the family's ladder; a *seed* draws the rest. The same (family, size, seed)
always gives the same text, so a witness is reproducible from its three numbers.
-/
namespace RelationsWitness

structure Rng where
  s : UInt64
  deriving Inhabited

abbrev G := StateM Rng

def next : G UInt64 := modifyGet fun (r : Rng) =>
  let x : UInt64 := r.s ^^^ (r.s <<< (13 : UInt64))
  let x : UInt64 := x ^^^ (x >>> (7 : UInt64))
  let x : UInt64 := x ^^^ (x <<< (17 : UInt64))
  (x, ⟨x⟩)

def below (n : Nat) : G Nat := do return (← next).toNat % max n 1
def chance (pct : Nat) : G Bool := do return (← below 100) < pct
def pick [Inhabited α] (xs : Array α) : G α := do return xs[← below xs.size]!
def times (n : Nat) (f : Nat → G α) : G (List α) := (List.range n).mapM f

inductive Family
  | unify | lists | graph | arith | mixed
  deriving Repr, BEq, Inhabited

def Family.all : Array Family := #[.unify, .lists, .graph, .arith, .mixed]

def Family.index : Family → Nat
  | .unify => 0 | .lists => 1 | .graph => 2 | .arith => 3 | .mixed => 4

def Family.name : Family → String
  | .unify => "unify" | .lists => "lists" | .graph => "graph" | .arith => "arith" | .mixed => "mixed"

/-- The size ladder: equalities, list length, graph nodes, recursion steps, nesting depth. -/
def Family.sizes : Family → Array Nat
  | .unify => #[2, 4, 8, 16, 32]
  | .lists => #[3, 6, 12, 24, 48]
  | .graph => #[4, 8, 16, 32, 64]
  | .arith => #[8, 32, 128, 512, 2048]
  | .mixed => #[1, 2, 3, 4]

def rngFor (fam : Family) (size seed : Nat) : Rng :=
  let x : UInt64 := UInt64.ofNat (seed * 1000003 + size * 7919 + fam.index * 104729 + 1) * 0x9E3779B97F4A7C15
  ⟨if x == 0 then 1 else x⟩

def atom (vars : Array String) : G String := do
  let c ← below 100
  if !vars.isEmpty && c < 45 then pick vars
  else if c < 65 then return toString (← below 4)
  else if c < 75 then pick #["0.5", "1.5", "2.0", "0.0"]
  else if c < 90 then return "#'" ++ (← pick #["a", "b", "c"])
  else return "[]"

def term (vars : Array String) : Nat → G String
  | 0 => atom vars
  | d + 1 => do
    if ← chance 50 then atom vars else
    match ← below 3 with
    | 0 => do
      let ts ← times ((← below 3) + 1) fun _ => term vars d
      return "[" ++ ", ".intercalate ts ++ "]"
    | 1 => return s!"[{← term vars d}, & {← term vars d}]"
    | _ => return s!"pair({← term vars d}, {← term vars d})"

def ind (n : Nat) (l : String) : String := String.ofList (List.replicate n ' ') ++ l

def unindent (l : String) : String := String.ofList (l.toList.dropWhile (· == ' '))

/-- Unification and choice, no relations: `size` goals over the query and three fresh variables. -/
def genUnify (size : Nat) : G (List String) := do
  let vars := #["q", "r", "a", "b", "c"]
  let goals ← times size fun _ => do
    if ← chance 30 then
      let l ← term vars 2; let r ← term vars 2; let l2 ← term vars 2; let r2 ← term vars 2
      return [ind 4 "conde", ind 4 s!"| {l} == {r}", ind 4 s!"| {l2} == {r2}"]
    else return [ind 4 s!"{← term vars 2} == {← term vars 2}"]
  return ["run 0 (q, r):", ind 2 "fresh (a, b, c):"] ++ goals.flatten

def listLit (n : Nat) : G String := do
  let xs ← times n fun _ => atom #[]
  return "[" ++ ", ".intercalate xs ++ "]"

/-- appendo and membero over lists of `size` items, queried in one of five modes. -/
def genLists (size : Nat) : G (List String) := do
  let rels := [
    "relation appendo(l, s, out):", "  conde", "  | l == []", "    s == out", "  | fresh (a, d, res):",
    "      [a, & d] == l", "      pair(a, res) == out", "      appendo(d, s, res)", "",
    "relation membero(x, l):", "  fresh (a, d):", "    [a, & d] == l", "    conde", "    | x == a",
    "    | membero(x, d)", ""]
  let l ← listLit size
  let k ← below (size + 1)
  let l1 ← listLit k
  let l2 ← listLit (size - k)
  let query ← match ← below 5 with
    | 0 => pure [ind 2 s!"appendo(x, y, {l})"]
    | 1 => pure [ind 2 s!"appendo({l1}, {l2}, x)"]
    | 2 => pure [ind 2 s!"membero(x, {l})"]
    | 3 => pure [ind 2 "fresh (z):", ind 4 s!"appendo(x, z, {l})", ind 4 "membero(y, z)"]
    | _ => pure [ind 2 s!"appendo(x, [y], {l})"]
  return rels ++ ["run 0 (x, y):"] ++ query

/-- Left-recursive reachability over a random graph of `size` nodes, two edges each: tabling's fixpoint. -/
def genGraph (size : Nat) : G (List String) := do
  let edges ← times size fun i => times 2 fun _ => do return (i, ← below size)
  let facts := edges.flatten.map fun (i, j) => [ind 2 s!"| x == {i}", ind 4 s!"y == {j}"]
  let rels := ["relation edge(x, y):", "  conde"] ++ facts.flatten ++ ["",
    "relation path(x, y):", "  conde", "  | edge(x, y)", "  | fresh (z):", "      path(x, z)", "      edge(z, y)", ""]
  let query ← match ← below 3 with
    | 0 => pure [ind 2 s!"path({← below size}, x)"]
    | 1 => pure [ind 2 s!"path(x, {← below size})"]
    | _ => pure [ind 2 "path(x, y)"]
  return rels ++ ["run 0 (x, y):"] ++ query

/-- A count-down of `size` steps that folds integer and float arithmetic into its answer. -/
def genArith (size : Nat) : G (List String) := do
  let a ← pick #["1", "2", "3", "7"]
  let b ← pick #["5", "7", "1"]
  let c ← pick #["3", "5", "1"]
  let f1 ← pick #["1.5", "0.5", "2.0", "1.0"]
  let f2 ← pick #["0.25", "1.0", "0.0"]
  return ["relation count(n, acc, f, out):", "  conde", "  | n == 0", "    out == [acc, f]",
    "  | fresh (m, a2, f2, c):", "      c == lt(0, n)", "      c == true", "      m == sub(n, 1)",
    s!"      a2 == sub(add(mul(acc, {a}), rem(n, {b})), div(n, {c}))", s!"      f2 == sub(mul(f, {f1}), {f2})", "      count(m, a2, f2, out)", "",
    "run 0 (q):", ind 2 s!"count({size}, {← below 4}, {← pick #["0.5", "1.0", "0.0"]}, q)"]

/-- Random relations: recursion, choice, fresh variables, arithmetic and comparison, nested `size` deep. -/
def mixedGoal (rels : Array (String × Nat)) : Nat → Nat → Array String → G (List String)
  | 0, i, scope => leaf rels i scope
  | d + 1, i, scope => do
    let c ← below 100
    if c < 20 then
      let alts ← times ((← below 2) + 2) fun _ => do
        let first ← leaf rels (i + 2) scope
        let rest ← if ← chance 50 then mixedGoal rels d (i + 2) scope else pure []
        return match first with
          | f :: fs => [ind i ("| " ++ unindent f)] ++ fs ++ rest
          | [] => []
      return [ind i "conde"] ++ alts.flatten
    else if c < 35 then
      let v := s!"v{i}{d}"
      let body ← mixedGoal rels d (i + 2) (scope.push v)
      return [ind i s!"fresh ({v}):"] ++ body
    else leaf rels i scope
where
  leaf (rels : Array (String × Nat)) (i : Nat) (scope : Array String) : G (List String) := do
    let c ← below 100
    let num : G String := do if !scope.isEmpty && (← chance 60) then pick scope else return toString (← below 5)
    if !rels.isEmpty && c < 30 then
      let (nm, ar) ← pick rels
      let args ← times ar fun _ => term scope 1
      return [ind i s!"{nm}({", ".intercalate args})"]
    else if !scope.isEmpty && c < 45 then
      return [ind i s!"{← pick scope} == {← pick #["add", "sub", "mul"]}({← num}, {← num})"]
    else if !scope.isEmpty && c < 52 then
      return [ind i s!"{← pick scope} == {← pick #["lt", "le"]}({← num}, {← num})"]
    else return [ind i s!"{← term scope 2} == {← term scope 2}"]

def genMixed (size : Nat) : G (List String) := do
  let nrel ← (· + 1) <$> below 3
  let rels ← (List.range nrel).toArray.mapM fun i => do return (s!"r{i}", (← below 3) + 1)
  let defs ← rels.toList.mapM fun (nm, ar) => do
    let ps := (List.range ar).toArray.map (s!"p{·}")
    let alts ← times ((← below 2) + 2) fun _ => do
      let g ← mixedGoal rels size 4 ps
      return match g with
        | f :: fs => [ind 2 ("| " ++ unindent f)] ++ fs
        | [] => []
    return [s!"relation {nm}({", ".intercalate ps.toList}):", "  conde"] ++ alts.flatten ++ [""]
  let q ← mixedGoal rels size 2 #["q", "r"]
  return defs.flatten ++ [s!"run {(← below 6) + 1} (q, r):"] ++ q

def program (fam : Family) (size seed : Nat) : String :=
  let g := match fam with
    | .unify => genUnify size | .lists => genLists size | .graph => genGraph size
    | .arith => genArith size | .mixed => genMixed size
  "\n".intercalate (g.run' (rngFor fam size seed)) ++ "\n"

end RelationsWitness
