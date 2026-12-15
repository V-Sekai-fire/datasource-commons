-- SPDX-License-Identifier: Apache-2.0
/-!
# Spike: stream nodes rewritten in place

A model of the kernel's stream search (relations/slang/KanrenSlang/Search.lean, `whnf`): streams are nodes in
a heap, and forcing follows the kernel's rules for `mplus` (with its swap), `bind`, `imm` and a relation call.
Two strategies run the same programs:

- `alloc` (the kernel today): each step that moves past a node allocates new `mplus`, `imm` and `bind` nodes and
  drops the old ones, which nothing reclaims until the run ends: the heap grows with the steps.
- `inplace`: the step rewrites the node it consumed (and the child it returned) instead, and a node consumed for
  good (a call once expanded, an `mplus` whose left side ended, a `cons` the driver read) goes to a free list
  that `alloc` takes from first: the heap grows with the live streams.

In-place is safe only while each node has one owner. `check` counts, before every rewrite, the pointers to the
node from the nodes reachable from the roots, and records a violation past one; a node being forced does not own the child it is forcing (that pointer
is stale until the child's result comes back). The planted program `dup`
shares one stream between both sides of an `mplus`, as a copied child pointer would (the kernel's `wait_map`
and tabling copies): `inplace` must then give other answers and `check` must see it.
-/

inductive Goal where
  | succeed
  | fail
  | push (x : Nat)                       -- put x before the state (a unification that extends the answer)
  | test (p : List Nat → Bool)           -- keep the state if p holds
  | disj (g h : Goal)                    -- conde
  | conj (g h : Goal)                    -- a goal then another, over each answer (bind)
  | perm (l : List Nat)                  -- a relation call: every order of l, delayed (imm of a call node)
  | dup (g : Goal)                       -- planted: one stream on both sides of an mplus

/-- perm's body: no element left, or each element first and the rest after it. -/
def permBody : List Nat → Goal
  | [] => .succeed
  | l => l.foldr (fun x acc => .disj (.conj (.push x) (.perm (l.erase x))) acc) .fail

inductive Node where
  | nil
  | cons (st : List Nat) (rest : Nat)
  | imm (s : Nat)
  | mplus (a b : Nat)
  | bind (a : Nat) (g : Goal)
  | call (l : List Nat) (st : List Nat)
  | free

instance : Inhabited Node := ⟨.nil⟩

structure Heap where
  nodes : Array Node := #[.nil]        -- node 0: the one shared empty stream, never rewritten or freed
  freeList : List Nat := []
  allocs : Nat := 0
  steps : Nat := 0
  reuse : Bool
  check : Bool
  roots : List Nat := []
  forcing : List Nat := []           -- nodes whose first child is being forced: that pointer is stale until it returns
  violations : Nat := 0

abbrev M := StateM Heap

def node (i : Nat) : M Node := return (← get).nodes[i]!
def setN (i : Nat) (n : Node) : M Unit := modify fun h => { h with nodes := h.nodes.set! i n }

def alloc (n : Node) : M Nat := modifyGet fun h =>       -- modifyGet: the array stays unshared, so set/push are in place
  match h.reuse, h.freeList with
  | true, i :: rest => (i, { h with nodes := h.nodes.set! i n, freeList := rest, allocs := h.allocs + 1 })
  | _, _ => (h.nodes.size, { h with nodes := h.nodes.push n, allocs := h.allocs + 1 })

/-- A node consumed for good goes to the free list (in place only; node 0 is never freed). -/
def release (i : Nat) : M Unit := do
  if (← get).reuse && i != 0 then modify fun h => { h with nodes := h.nodes.set! i .free, freeList := i :: h.freeList }

def children : Node → List Nat
  | .cons _ r => [r] | .imm s => [s] | .mplus a b => [a, b] | .bind a _ => [a] | _ => []

/-- Pointers to `t` from the nodes reachable from the roots, by a walk with fuel (the heap's size). -/
def owners (h : Heap) (t : Nat) : Nat := Id.run do
  let mut seen : Array Bool := Array.replicate h.nodes.size false
  let mut stack := h.roots
  let mut count := 0
  let mut fuel := h.nodes.size * 4 + 16
  while fuel > 0 do
    fuel := fuel - 1
    match stack with
    | [] => fuel := 0
    | i :: rest =>
      stack := rest
      if i != 0 && !seen[i]! then
        seen := seen.set! i true
        -- a node being forced holds a stale pointer to the child it is forcing: whnf takes the child's result
        -- instead, as the kernel's whnf reads the node's other fields from its C stack
        let cs := if h.forcing.contains i then (children h.nodes[i]!).drop 1 else children h.nodes[i]!
        for c in cs do
          if c == t then count := count + 1
          stack := c :: stack
  return count

/-- Before a rewrite in place: the node must have at most one owner. -/
def guardOwner (i : Nat) : M Unit := do
  let h ← get
  if h.check && i != 0 && owners h i > 1 then set { h with violations := h.violations + 1 }

def withRoot (r : Nat) (k : M α) : M α := do
  modify fun h => { h with roots := r :: h.roots, forcing := r :: h.forcing }
  let x ← k
  modify fun h => { h with roots := h.roots.drop 1, forcing := h.forcing.drop 1 }
  return x

def eval : Goal → List Nat → M Nat
  | .succeed, st => alloc (.cons st 0)
  | .fail, _ => return 0
  | .push x, st => alloc (.cons (x :: st) 0)
  | .test p, st => if p st then alloc (.cons st 0) else return 0
  | .disj g h, st => do let a ← eval g st; let b ← eval h st; alloc (.mplus a b)
  | .conj g h, st => do let a ← eval g st; alloc (.bind a h)
  | .perm l, st => do let c ← alloc (.call l st); alloc (.imm c)
  | .dup g, st => do let a ← eval g st; alloc (.mplus a a)

/-- A stream computed to nil, cons or imm, by the kernel's rules. -/
partial def whnf (s : Nat) : M Nat := do
  modify fun h => { h with steps := h.steps + 1 }
  let reuse := (← get).reuse
  match ← node s with
  | .nil | .cons .. | .imm _ | .free => return s
  | .call l st => do let e ← eval (permBody l) st; release s; whnf e
  | .mplus a b => do
    let a' ← withRoot s (whnf a)
    match ← node a' with
    | .cons x r =>
      if reuse then do guardOwner s; guardOwner a'; setN s (.mplus r b); setN a' (.cons x s); return a'
      else do let m ← alloc (.mplus r b); alloc (.cons x m)
    | .imm i =>                                                    -- the swap: b goes first next time
      if reuse then do guardOwner s; guardOwner a'; setN s (.mplus b i); setN a' (.imm s); return a'
      else do let m ← alloc (.mplus b i); alloc (.imm m)
    | _ => do release s; whnf b                                    -- a ended
  | .bind a g => do
    let a' ← withRoot s (whnf a)
    match ← node a' with
    | .cons x r => do
      let e ← eval g x
      if reuse then do guardOwner s; guardOwner a'; setN s (.bind r g); setN a' (.mplus e s); whnf a'
      else do let b ← alloc (.bind r g); let m ← alloc (.mplus e b); whnf m
    | .imm i =>
      if reuse then do guardOwner s; guardOwner a'; setN s (.bind i g); setN a' (.imm s); return a'
      else do let b ← alloc (.bind i g); alloc (.imm b)
    | _ => do release s; return 0

/-- The driver: every answer, in order. Tracks the heap's high-water mark (its size: freed nodes are reused). -/
partial def drive (s : Nat) (acc : Array (List Nat)) : M (Array (List Nat)) := do
  modify fun h => { h with roots := [s] }
  let s' ← whnf s
  match ← node s' with
  | .cons x r => do release s'; drive r (acc.push x.reverse)
  | .imm i => do release s'; drive i acc
  | _ => return acc

structure Result where
  answers : Array (List Nat)
  steps : Nat
  allocs : Nat
  peak : Nat
  violations : Nat

def run (g : Goal) (reuse check : Bool) : Result :=
  let (ans, h) := (do let s ← eval g []; drive s #[]).run { reuse, check }
  { answers := ans, steps := h.steps, allocs := h.allocs, peak := h.nodes.size, violations := h.violations }

def range1 (n : Nat) : List Nat := (List.range n).map (· + 1)

/-- cycle_b's shape: every order of n events, kept when 2 comes before 4 and 1 before 3 (a generate-and-test). -/
def before (x y : Nat) (l : List Nat) : Bool :=
  match l.findIdx? (· == x), l.findIdx? (· == y) with
  | some i, some j => i < j | _, _ => false

def filtered (n : Nat) : Goal := .conj (.perm (range1 n)) (.test fun st => before 2 4 st.reverse && before 1 3 st.reverse)

def row (name : String) (g : Goal) : IO Bool := do
  let a := run g false false
  let b := run g true false
  let same := a.answers == b.answers
  IO.println s!"{name}: answers {a.answers.size} (identical order: {same}) | steps {a.steps} | alloc: nodes {a.allocs}, peak {a.peak} | inplace: nodes {b.allocs}, peak {b.peak}"
  return same

def main : IO UInt32 := do
  let mut ok := true
  IO.println "-- every order of 1..n (perm), and a generate-and-test over it (filtered)"
  for n in [3, 4, 5, 6] do
    ok := (← row s!"perm n={n}" (.perm (range1 n))) && ok
  for n in [4, 5, 6] do
    ok := (← row s!"filtered n={n}" (filtered n)) && ok
  IO.println "-- the ownership check: clean programs must show no violation (checked runs are slow: small n)"
  for n in [3, 4] do
    let r := run (filtered n) true true
    IO.println s!"checked inplace filtered n={n}: violations {r.violations}"
    ok := ok && r.violations == 0
  IO.println "-- planted: one stream shared by both sides of an mplus"
  let pg : Goal := .dup (.perm (range1 3))
  let a := run pg false false
  let b := run pg true true
  let caught := a.answers != b.answers && b.violations > 0
  IO.println s!"planted dup: alloc {a.answers.size} answers, inplace {b.answers.size} answers, differ {a.answers != b.answers}, violations {b.violations} -> {if caught then "caught" else "NOT CAUGHT"}"
  ok := ok && caught
  IO.println (if ok then "SPIKE PASS" else "SPIKE FAIL")
  return (if ok then 0 else 1)
