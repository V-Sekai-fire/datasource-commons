import Hidama.WitnessDag

/-!
# hidama — the relational-logic engine (`RelEngine`) as a plausible-witness DAG

A Lean model of the hidama query surface (`docs/hidama-design.md` §"The query surface is relational
logic"): "A relational database is a logic engine, and the query surface is relational logic in the
Datalog and miniKanren lineage. Ground facts are the tuples in relations, and rules are the queries,
views and policies, answered by inference." The surface is "composable typed relational operators
plus safe recursive rules under a least fixpoint, so relational algebra is its non-recursive
fragment … sets and not bags … absent facts in place of nulls", evaluated "goal-directed … top-down
… or through magic-sets over a bottom-up pass", with REBAC `check` as "a recursive join over the
relationship relations" (§"REBAC in the store"), kept fresh by "semi-naive delta maintenance".

## RISC-V philosophy: a tiny fixed kernel, everything else is rules-as-data

This module is written like a RISC-V core: a small set of **irreducible primitives** (the "base
ISA" of a relational engine), from which the full query power **composes as rules-as-data, never as
new engine code**. The evaluator (`evalGoal`/`continueBody`) is written ONCE and is never touched by
the later frontier layers — recursion, stratified negation, magic-sets, semi-naive views, REBAC
`check` and aggregation are all added downstream as `Rule`/`Fact` DATA plus their witnesses, with
zero evaluator edits. That is the whole thesis made literal.

### The irreducible kernel (= what `RelEngine.cpp` on `datasource-foundationdb@main` does today)

Grounded in the C++ reference `fdbserver/workloads/RelEngine.{h,cpp}` on the fork
`V-Sekai-fire/datasource-foundationdb` `main` (commit `bf8ad1f45235…`): "conjunctive rules
(head :- lit1, lit2, …) over functional binary [stored] relations plus the `ext_of` builtin … rules
are data, so new 'methods' (web_serve, rebac_apply, content_type) are stored rules, never new engine
code." The four kernel primitives, each a base witness below:

* **unification** (`unifyVal`/`unifyHead`/`unifyArgs`) — the C++ head-unify loop and body-literal
  unify loop (`evaluateGoal`/`continueBody`): one binding slot per variable index.
* **one resolution / inference step** (`evalGoal`) — goal × (rule | fact) → bindings / sub-goals
  (the C++ `evaluateGoal`: load rules whose head is `predicate`, else resolve the stored relation).
* **fact lookup** (`factMatch`) — the C++ stored-tuple read. The kernel (main) uses the **functional
  binary** case (`get`, ≤1 result, pattern `[some, none]`); the maximal engine widens the *same*
  primitive to **multi-valued** (`getRange`, 0..n), per `spike/5021-query-surface`.
* **bounded least-fixpoint driver** — two faithful forms. The top-down form is the C++ shared
  `fuelRemaining` counter that "bounds the derivation (rule-expansion steps) so recursion can't
  diverge", modelled as one global step budget threaded through `evalGoal` (`fuel` in → remaining
  out); it is `RelEngine.cpp@main` and terminates on the non-recursive fragment. Productive
  recursion over cyclic facts is the design's actual "least fixpoint": the separately-listed
  bottom-up semi-naive saturation (`saturate`), monotone over a finite derivable set → terminating
  and complete. Both are deterministic — key-ordered reads, list (not hash) iteration →
  "bit-identical under Sim2/BUGGIFY" (`RelEngine.h`).

### The two kept builtins (irreducible primitives, justified — NOT composable away)

A primitive stays in the kernel only if it cannot be composed from Horn rules over the stored facts:

* **`ext_of`** (`extOf`) — the C++ `extensionOf` builtin (bytes after the last `.`). The path→ext
  relation is **infinite** over all strings, so it can be neither an enumerable stored relation nor a
  finite rule set: irreducible, like a RISC-V base primitive. Kept.
* **`agg`/fold** (`agg_count`) — aggregation (count/sum). Horn-Datalog, even with stratified
  negation, provably cannot count an unbounded set, so a **fold builtin** is genuinely irreducible
  (the design's "aggregation = a fold builtin only if it's genuinely irreducible"). Kept — the one
  feature that is NOT pure rules-as-data; every *particular* aggregate is still data (which fold),
  only the fold step is primitive.

`neg` (negation-as-absence) is NOT a new primitive: it is a derived emptiness test over the
resolution primitive (`solutions.isEmpty`); safety/stratification is a property of the rule SET
(data). A one-line affordance in the fixed engine lets later layers add only data.

### Witness-DAG shape (framework: vendored `plausible-witness-dag` via `Hidama.WitnessDag`)

Each frontier node carries FOUR checks — gold (the oracle result), invariant (a property of a
correct model), control (a planted-false rule/composition), and fuzz (a seeded, deterministic,
double-run-bit-identical BUGGIFY sweep, differentially checked against an independent oracle). In
the TDD loop all four start RED; composing the feature as data turns gold+invariant+fuzz GREEN while
the control stays RED. Gold/control/fuzz are expressed as `Hidama.WitnessDag.Node`s and certified at
elaboration by `Node.holds` (the kernel-reducible twin of `plausible`'s `resolve`); the
`relengine-witnesses` executable runs the real `plausible`-backed `resolve`.
-/

namespace Hidama.RelEngine

open PlausibleWitnessDag
open Hidama.WitnessDag

/-! ## Term / rule / database model (faithful to the `RelEngine.cpp` serialization) -/

/-- A value is an opaque byte string; the textual `content_type` example makes `String` the
    faithful, decidable modelling choice. -/
abbrev Val := String
/-- A predicate / relation name. -/
abbrev Pred := String
/-- An argument pattern: a bound argument (`some`) or an output variable (`none`) — the C++
    `std::vector<Optional<Value>> argumentPattern`. -/
abbrev Pat := List (Option Val)

/-- A term is a per-rule variable index (C++ `kind 0`) or a constant (C++ `kind 1`). -/
inductive Term where
  | var (i : Nat)
  | const (v : Val)
  deriving Repr, DecidableEq, Inhabited

/-- A literal `pred(args)`; `neg` marks a (stratified) negated body literal. -/
structure Literal where
  pred : Pred
  args : List Term
  neg  : Bool := false
  deriving Repr, DecidableEq, Inhabited

/-- A rule `head :- body`; `varCount` is the binding-slot count (C++ `variableCount`). -/
structure Rule where
  head     : Literal
  body     : List Literal
  varCount : Nat
  deriving Repr, Inhabited

/-- A ground stored fact: a tuple in a relation. Multi-valued in general; the kernel (main) uses
    only the functional binary case. "absent facts in place of nulls": there is no null value — an
    absent optional attribute is simply a missing fact. -/
structure Fact where
  rel  : Pred
  args : List Val
  deriving Repr, DecidableEq, BEq, Inhabited

/-- The stored program: ground facts + rules, both "data" (C++ keyspaces for stored tuples/rules). -/
structure Db where
  facts : List Fact := []
  rules : List Rule := []
  deriving Repr, Inhabited

/-! ## Kernel primitive 1 — unification -/

/-- Resolve a term under the current bindings (C++ `resolveTerm`). -/
def resolveTerm (t : Term) (b : List (Option Val)) : Option Val :=
  match t with
  | .const v => some v
  | .var i   => (b[i]?).join

/-- Unify one term against a concrete value: a constant must match; a variable binds if free, else
    must already equal the value (the C++ head/body unify step). -/
def unifyVal (t : Term) (v : Val) (b : List (Option Val)) : Option (List (Option Val)) :=
  match t with
  | .const c => if c == v then some b else none
  | .var i =>
      match (b[i]?).join with
      | some e => if e == v then some b else none
      | none   => some (b.set i (some v))

/-- Unify a rule head's arguments against the bound positions of a query pattern (output positions,
    `none`, are filled later by the body) — the C++ head-unification loop. -/
def unifyHead : List Term → Pat → List (Option Val) → Option (List (Option Val))
  | [], [], b => some b
  | t :: ts, p :: ps, b =>
      match p with
      | none   => unifyHead ts ps b
      | some v => (unifyVal t v b).bind (unifyHead ts ps)
  | _, _, _ => none

/-- Unify a body literal's arguments against a ground sub-solution tuple — the C++ loop that extends
    the bindings from a sub-goal's solution. -/
def unifyArgs : List Term → List Val → List (Option Val) → Option (List (Option Val))
  | [], [], b => some b
  | t :: ts, v :: vs, b => (unifyVal t v b).bind (unifyArgs ts vs)
  | _, _, _ => none

/-! ## Kept builtins — `ext_of` and the `agg`/fold -/

/-- `ext_of`: the extension after the last `.` (C++ `extensionOf`), empty if none. -/
def extOf (path : Val) : Val :=
  let parts := path.splitOn "."
  if parts.length ≤ 1 then "" else parts.getLastD ""

/-- Set-semantics de-duplication ("sets and not bags"): keep the first occurrence only. -/
def nub [BEq α] : List α → List α
  | [] => []
  | x :: xs => x :: (nub xs).filter (fun y => !(y == x))

/-! ## Kernel primitives 2–4 — resolution step, fact lookup, bounded fixpoint driver

The whole evaluator is `evalGoal`/`continueBody`. `fuel` is one GLOBAL step budget threaded through
evaluation (faithful to the C++ shared `fuelRemaining`): each goal/builtin step spends one unit, so
total work is bounded by `fuel` — derivation and any recursion in the DATA always terminate, even on
cyclic facts. This surface is NOT edited by any later frontier layer. -/

/-- All facts in `pred` consistent with the bound positions of `pat` (the fact-read primitive;
    multi-valued, with the kernel's functional `get` as the ≤1 case). -/
def factMatchF (facts : List Fact) (pred : Pred) (pat : Pat) : List (List Val) :=
  (facts.filter (fun f =>
      f.rel == pred && f.args.length == pat.length &&
      (List.zip pat f.args).all (fun pa => match pa.1 with | some v => v == pa.2 | none => true)))
    |>.map (·.args)
def factMatch (db : Db) (pred : Pred) (pat : Pat) : List (List Val) := factMatchF db.facts pred pat

/-- Thread the global fuel left-to-right across a list, concatenating the per-element results
    (deterministic, key-ordered — no reordering, no hash iteration). -/
def threadFold {α β} (f : α → Nat → (List β × Nat)) : List α → Nat → (List β × Nat)
  | [],      fuel => ([], fuel)
  | x :: xs, fuel =>
      let (r1, f1) := f x fuel
      let (r2, f2) := threadFold f xs f1
      (r1 ++ r2, f2)

mutual
/-- One resolution / inference step on `pred(pat)` (C++ `evaluateGoal`). With `union := false`
    (kernel / main) rules shadow the stored facts; with `union := true` (maximal, `spike/5021`) a
    predicate that is both stored and derived unions its facts and its rule-derived tuples. -/
partial def evalGoal (db : Db) (pred : Pred) (pat : Pat) (union : Bool) (fuel : Nat)
    : List (List Val) × Nat :=
  match fuel with
  | 0 => ([], 0)
  | f0 + 1 =>
    let rules := db.rules.filter (fun r => r.head.pred == pred)
    if rules.isEmpty then (factMatch db pred pat, f0)
    else
      let (rSols, fRem) := threadFold (fun r fl =>
        if r.head.args.length == pat.length then
          match unifyHead r.head.args pat (List.replicate r.varCount (none : Option Val)) with
          | some b => continueBody db r 0 b union fl
          | none   => ([], fl)
        else ([], fl)) rules f0
      if union then (rSols ++ factMatch db pred pat, fRem) else (rSols, fRem)

/-- Solve a rule body from `idx` under `b`; on completion snapshot the head (C++ `continueBody`).
    Handles the `ext_of` and `agg_count` builtins and the `neg` (negation-as-absence) affordance;
    otherwise resolves a relation literal and extends the bindings from each sub-solution. -/
partial def continueBody (db : Db) (r : Rule) (idx : Nat) (b : List (Option Val)) (union : Bool)
    (fuel : Nat) : List (List Val) × Nat :=
  match fuel with
  | 0 => ([], 0)
  | f0 + 1 =>
    match r.body[idx]? with
    | none => ([ r.head.args.map (fun t => (resolveTerm t b).getD "") ], f0 + 1)
    | some lit =>
      if lit.neg then
        let subPat := lit.args.map (fun t => resolveTerm t b)
        if subPat.all (·.isSome) then
          let (subs, fl) := evalGoal db lit.pred subPat union f0
          if subs.isEmpty then continueBody db r (idx + 1) b union fl else ([], fl)
        else ([], f0)
      else match lit.pred, lit.args with
      | "ext_of", [p, o] =>
          match resolveTerm p b with
          | some path => match unifyVal o (extOf path) b with
                         | some b' => continueBody db r (idx + 1) b' union f0
                         | none    => ([], f0)
          | none => ([], f0)
      | "agg_count", [sp, k, o] =>
          match resolveTerm sp b, resolveTerm k b with
          | some subPred, some key =>
              let (subs, fl) := evalGoal db subPred [some key, none] union f0
              let n := (nub (subs.map (·.getD 1 ""))).length
              match unifyVal o (toString n) b with
              | some b' => continueBody db r (idx + 1) b' union fl
              | none    => ([], fl)
          | _, _ => ([], f0)
      | _, _ =>
          let (subs, fl) := evalGoal db lit.pred (lit.args.map (fun t => resolveTerm t b)) union f0
          threadFold (fun sol fll =>
            match unifyArgs lit.args sol b with
            | some b' => continueBody db r (idx + 1) b' union fll
            | none    => ([], fll)) subs fl
end

/-- Set-semantics query against the maximal engine (facts ∪ rules). -/
def solve (db : Db) (pred : Pred) (pat : Pat) (fuel : Nat := 2000) : List (List Val) :=
  nub (evalGoal db pred pat true fuel).1

/-- The minimal kernel query = `RelEngine.cpp` on `main`: rules shadow the facts (`union := false`). -/
def kernelSolve (db : Db) (pred : Pred) (pat : Pat) (fuel : Nat := 2000) : List (List Val) :=
  nub (evalGoal db pred pat false fuel).1

/-! ## Kernel primitive 4b — the bottom-up least-fixpoint driver

Naive top-down SLD (`evalGoal`) is exactly `RelEngine.cpp@main` and terminates on the non-recursive
fragment (content_type, joins). Productive RECURSION over cyclic facts is the design's "safe
recursive rules under a least fixpoint" (`spike/5021`'s "depth-bounded least fixpoint"): the engine's
second, separately-listed kernel primitive — a bottom-up semi-naive saturation that iterates the
immediate-consequence step to the least fixpoint. It terminates (monotone over a finite set of
derivable facts) and is complete. `bodySolve` resolves a rule body against the CURRENT facts only
(no rule descent); `tpStep` is one immediate-consequence round; `saturate` iterates to fixpoint. -/

/-- Solve a rule body against the current facts only (the bottom-up one-step), handling the `ext_of`
    and `agg_count` builtins and the `neg` affordance. Returns the complete bindings per solution. -/
partial def bodySolve (facts : List Fact) : List Literal → List (Option Val) → List (List (Option Val))
  | [], b => [b]
  | lit :: rest, b =>
    if lit.neg then
      let subPat := lit.args.map (fun t => resolveTerm t b)
      if subPat.all (·.isSome) then
        if (factMatchF facts lit.pred subPat).isEmpty then bodySolve facts rest b else []
      else []
    else match lit.pred, lit.args with
    | "ext_of", [p, o] =>
        match resolveTerm p b with
        | some path => match unifyVal o (extOf path) b with
                       | some b' => bodySolve facts rest b'
                       | none    => []
        | none => []
    | "agg_count", [sp, k, o] =>
        match resolveTerm sp b, resolveTerm k b with
        | some subPred, some key =>
            let n := (nub ((factMatchF facts subPred [some key, none]).map (·.getD 1 ""))).length
            match unifyVal o (toString n) b with
            | some b' => bodySolve facts rest b'
            | none    => []
        | _, _ => []
    | _, _ =>
        (factMatchF facts lit.pred (lit.args.map (fun t => resolveTerm t b))).flatMap (fun sol =>
          match unifyArgs lit.args sol b with
          | some b' => bodySolve facts rest b'
          | none    => [])

/-- One immediate-consequence round: every head tuple derivable from the current facts. -/
def tpStep (db : Db) : List Fact :=
  db.rules.flatMap (fun r =>
    (bodySolve db.facts r.body (List.replicate r.varCount (none : Option Val))).map (fun b =>
      { rel := r.head.pred, args := r.head.args.map (fun t => (resolveTerm t b).getD "") }))

/-- Iterate to the least fixpoint, bounded by `rounds` (terminates early at saturation). -/
def saturate : Db → Nat → Db
  | db, 0 => db
  | db, n + 1 =>
      let derived := (tpStep db).filter (fun f => !(db.facts.contains f))
      if derived.isEmpty then db else saturate { db with facts := nub (db.facts ++ derived) } n

/-- Goal query via the least fixpoint: saturate, then read the matching tuples. Used for recursive
    relations (recursion, REBAC `check`, materialized views); `content_type`-style queries with an
    infinite builtin relation stay goal-directed top-down (`solve`). -/
def solveFix (db : Db) (pred : Pred) (pat : Pat) (rounds : Nat := 64) : List (List Val) :=
  nub (factMatchF (saturate db rounds).facts pred pat)

/-! ## Witness-node builders (over the shared `Hidama.WitnessDag` glue) -/

/-- A query witness node: the deterministic kernel walk at an escalating budget is the `Readback`;
    `plausible` certifies the gold tuple exists. A gold node expects `.found code`; a planted-false
    control (a broken `db`/rule but the SAME gold) expects `.provablyNone`. -/
def queryNode (name : String) (db : Db) (pred : Pred) (pat : Pat) (gold : List Val) (code : Nat)
    (expect : Outcome) (union : Bool := true) : Node (List Val) :=
  let rb : Nat → Readback (List Val) := fun steps =>
    let sols := nub (evalGoal db pred pat union steps).1
    if sols.contains gold then
      { value := gold, found := true, witnessIdx := code, budgetHit := false }
    else
      { value := [], found := false,
        budgetHit := (nub (evalGoal db pred pat union 8000).1).contains gold }
  { query := name, readback := rb,
    candidate := fun lvl c => c == code && (rb lvl.walkSteps).found, expect := expect }

/-- A fuzz hypothesis node: `hyp s = false` means seed `s` is a bug counterexample. A correct model
    expects `.provablyNone` (no counterexample in the corpus); a control expects `.found badSeed`. -/
def fuzzNode (name : String) (corpus : Nat) (hyp : Nat → Bool) (expect : Outcome) : Node Nat :=
  let rb : Nat → Readback Nat := fun steps =>
    match (List.range (min corpus steps)).find? (fun s => !(hyp s)) with
    | some s => { value := s, found := true, witnessIdx := s, budgetHit := false }
    | none   => { value := 0, found := false,
                  budgetHit := ((List.range corpus).find? (fun s => !(hyp s))).isSome }
  { query := name, readback := rb,
    candidate := fun _lvl c => c < corpus && !(hyp c), expect := expect }

/-! ## FUZZ infrastructure — BUGGIFY-style determinism + an independent differential oracle

The FDB determinism bar in Lean: evaluation is a pure, total, key-ordered function over `List`s with
no hash iteration, so the same seed gives bit-identical solutions (double-run identity). Adversarial
graphs (cycles, self-loops, duplicate facts, boundary sizes) are generated from a seed and checked
against a SECOND, independent transitive-closure implementation (differential testing). -/

/-- A deterministic LCG, for reproducible seeded corpora (no RNG state, no IO). -/
def lcg (s : Nat) : Nat := (s * 1103515245 + 12345) % 2147483648
def nodeName (i : Nat) : Val := "n" ++ toString i

def iterateN (f : α → α) : Nat → α → α
  | 0,     x => x
  | n + 1, x => iterateN f n (f x)

/-- Order/dup-insensitive set equality ("sets and not bags"). -/
def seteq [BEq α] (a b : List α) : Bool := a.all (b.contains ·) && b.all (a.contains ·)

/-- Generate `k` adversarial `edge` facts over `n` nodes from `seed` (self-loops / duplicate edges
    arise naturally → cyclic, self-referential and dense cases across the corpus). -/
def genEdges : Nat → Nat → Nat → List Fact
  | 0,     _, _ => []
  | k + 1, s, n =>
      let s1 := lcg s
      let s2 := lcg s1
      { rel := "edge", args := [nodeName (s1 % n), nodeName (s2 % n)] } :: genEdges k s2 n

def edgesOf (db : Db) : List (Val × Val) :=
  (db.facts.filter (·.rel == "edge")).filterMap (fun f => match f.args with
    | [x, y] => some (x, y) | _ => none)

/-- Independent transitive-closure oracle (a SECOND implementation): saturate by repeated self-join. -/
def tcOnce (edges cur : List (Val × Val)) : List (Val × Val) :=
  nub (cur ++ cur.flatMap (fun p => (edges.filter (·.1 == p.2)).map (fun e => (p.1, e.2))))
def tcOracle (db : Db) : List (Val × Val) :=
  let e := edgesOf db
  iterateN (tcOnce e) (db.facts.length + 2) e

/-! ## KERNEL BASE WITNESSES (frontier start = `RelEngine.cpp@main`) -/

/-- The flagship stored relation: `mime` maps a file extension to a MIME type (functional binary). -/
def mimeDb : Db :=
  { facts := [ { rel := "mime", args := ["html", "text/html"] },
               { rel := "mime", args := ["css",  "text/css"] },
               { rel := "mime", args := ["png",  "image/png"] } ] }

-- K2 · fact lookup.
def k2Gold : Node (List Val) :=
  queryNode "K2 fact lookup: mime(html)=text/html" mimeDb "mime" [some "html", none]
    ["html", "text/html"] 1 (.found 1)
#guard k2Gold.holds                                                   -- gold (via the DAG)
#guard (kernelSolve mimeDb "mime" [some "html", none]).length == 1    -- invariant: functional (≤1)
#guard !((kernelSolve mimeDb "mime_WRONG" [some "html", none]).contains ["html", "text/html"])  -- control

-- K1 · unification.
#guard (unifyVal (.var 0) "html" [none]) == some [some "html"]        -- gold: a free variable binds
#guard (unifyVal (.var 0) "css" [some "html"]) == none                -- invariant: no re-bind on conflict
#guard (unifyVal (.const "html") "css" []) == none                    -- control: conflicting constant fails

-- K3 · one resolution step: a one-body rule head fires (goal × rule → bindings).
def idRuleDb : Db :=
  { facts := [ { rel := "p", args := ["x"] } ],
    rules := [ { head := { pred := "q", args := [.var 0] },
                 body := [ { pred := "p", args := [.var 0] } ], varCount := 1 } ] }
def k3Gold : Node (List Val) :=
  queryNode "K3 one resolution step: q(X):-p(X)" idRuleDb "q" [none] ["x"] 3 (.found 3)
#guard k3Gold.holds                                                   -- gold
#guard (solve idRuleDb "q" [none]).length == 1                        -- invariant: derived = base
#guard (solve idRuleDb "undefined" [none]).isEmpty                    -- control: no fact, no rule

-- K4 · bounded least-fixpoint driver: zero fuel derives nothing; enough fuel resolves.
#guard (evalGoal idRuleDb "q" [none] true 8).1.contains ["x"]         -- gold: adequate fuel resolves
#guard (evalGoal idRuleDb "q" [none] true 0).1.isEmpty                -- invariant: fuel 0 halts
#guard (evalGoal idRuleDb "q" [none] true 1).1.isEmpty                -- control: budget below first step

/-! ## COMPOSED WITNESS — `content_type` (join + the `ext_of` builtin), rules-as-data

`ctype(Path, Type) :- ext_of(Path, Ext), mime(Ext, Type)` is a stored 2-literal rule — NO engine
code, pure data over the fixed kernel (K1–K4 + `ext_of`). The C++ "evaluate `content_type` as a
stored 2-literal rule". -/

def ctypeDb : Db :=
  { mimeDb with
    rules := [ { head := { pred := "ctype", args := [.var 0, .var 1] },
                 body := [ { pred := "ext_of", args := [.var 0, .var 2] },
                           { pred := "mime",   args := [.var 2, .var 1] } ], varCount := 3 } ] }
/-- The planted-false control: a one-literal rule that only extracts the extension (no `mime` join). -/
def ctypeDbBroken : Db :=
  { mimeDb with
    rules := [ { head := { pred := "ctype", args := [.var 0, .var 1] },
                 body := [ { pred := "ext_of", args := [.var 0, .var 1] } ], varCount := 2 } ] }

def ctypeGold : Node (List Val) :=
  queryNode "content_type /index.html = text/html" ctypeDb "ctype" [some "/index.html", none]
    ["/index.html", "text/html"] 2 (.found 2)
def ctypeControl : Node (List Val) :=
  queryNode "content_type (broken: no mime literal)" ctypeDbBroken "ctype" [some "/index.html", none]
    ["/index.html", "text/html"] 2 .provablyNone
#guard ctypeGold.holds                                                               -- gold (via the DAG)
#guard (solve ctypeDb "ctype" [some "/site/main.css", none]).contains ["/site/main.css", "text/css"]  -- gold 2
#guard (solve ctypeDb "ctype" [some "/index.html", none]).length == 1                -- invariant: functional
#guard ctypeControl.holds                                        -- control: broken rule is provablyNone
#guard (solve ctypeDb "ctype" [some "/archive.zip", none]).isEmpty  -- control: unknown ext absent, not null

/-! ## FRONTIER +1 — recursion = least fixpoint over recursive rules (rules-as-data)

"safe recursive rules under a least fixpoint, so relational algebra is its non-recursive fragment"
(`spike/5021`: "SAFE RECURSION under a depth-bounded least fixpoint … facts and rules are unioned").
No engine code: `reach` is a recursive rule, and the fixed global-fuel driver (K4) bounds it on
cycles. -/

/-- A directed graph with a cycle a→b→c→a. -/
def reachDb : Db :=
  { facts := [ { rel := "edge", args := ["a", "b"] },
               { rel := "edge", args := ["b", "c"] },
               { rel := "edge", args := ["c", "a"] } ],
    rules := [ { head := { pred := "reach", args := [.var 0, .var 1] },
                 body := [ { pred := "edge", args := [.var 0, .var 1] } ], varCount := 2 },
               { head := { pred := "reach", args := [.var 0, .var 1] },
                 body := [ { pred := "edge",  args := [.var 0, .var 2] },
                           { pred := "reach", args := [.var 2, .var 1] } ], varCount := 3 } ] }
/-- The planted-false control: the NON-recursive rule set (direct edges only). -/
def reachFlatDb : Db :=
  { reachDb with rules := [ { head := { pred := "reach", args := [.var 0, .var 1] },
                              body := [ { pred := "edge", args := [.var 0, .var 1] } ],
                              varCount := 2 } ] }

/-- A query node backed by the least-fixpoint driver (`solveFix`), for recursive relations. -/
def fixNode (name : String) (db : Db) (pred : Pred) (pat : Pat) (gold : List Val) (code : Nat)
    (expect : Outcome) : Node (List Val) :=
  let rb : Nat → Readback (List Val) := fun steps =>
    let sols := solveFix db pred pat steps
    if sols.contains gold then { value := gold, found := true, witnessIdx := code, budgetHit := false }
    else { value := [], found := false, budgetHit := (solveFix db pred pat 256).contains gold }
  { query := name, readback := rb,
    candidate := fun lvl c => c == code && (rb lvl.walkSteps).found, expect := expect }

def reachGold : Node (List Val) :=
  fixNode "recursion: a reaches c transitively" reachDb "reach" [some "a", none] ["a", "c"] 4 (.found 4)
def reachControl : Node (List Val) :=
  fixNode "recursion (broken: non-recursive)" reachFlatDb "reach" [some "a", none] ["a", "c"] 4
    .provablyNone
#guard reachGold.holds                                                -- gold: transitive reach (a→b→c)
#guard (solveFix reachDb "reach" [some "a", none]).length == 3        -- invariant: terminates on cycle, {a,b,c}
#guard reachControl.holds                                             -- control: non-recursive is provablyNone

-- fuzz (BUGGIFY × witness-DAG): a seeded corpus of adversarial graphs, differentially checked
-- against the independent TC oracle, double-run bit-identical.
def genReachDb (seed : Nat) : Db :=
  let n := 2 + seed % 4
  { facts := genEdges (n + seed % 5) (lcg (seed + 1)) n, rules := reachDb.rules }
def engReach (db : Db) : List Val :=
  (solveFix db "reach" [some (nodeName 0), none]).filterMap (fun t => t[1]?)
def oraReach (db : Db) : List Val := ((tcOracle db).filter (·.1 == nodeName 0)).map (·.2)
/-- Good hypothesis: recursion matches the oracle AND is deterministic (double-run, set-not-bag). -/
def recFuzzGoodHyp (seed : Nat) : Bool :=
  let db := genReachDb seed
  let s1 := solveFix db "reach" [some (nodeName 0), none]
  seteq (engReach db) (oraReach db) && s1 == solveFix db "reach" [some (nodeName 0), none]
    && s1 == nub s1
/-- Planted-false hypothesis: the NON-recursive rule set diverges from the oracle on some seed. -/
def recFuzzControlHyp (seed : Nat) : Bool :=
  seteq (engReach { genReachDb seed with rules := reachFlatDb.rules }) (oraReach (genReachDb seed))
def recFuzzGood : Node Nat := fuzzNode "recursion vs TC oracle (fuzz)" 32 recFuzzGoodHyp .provablyNone
#guard recFuzzGood.holds                                              -- fuzz: clean across the seeded corpus
#guard (List.range 32).any (fun s => !(recFuzzControlHyp s))          -- control diverges under fuzz

/-! ## FRONTIER +2 — stratified negation (rules-as-data)

"sets and not bags … absent facts in place of nulls … Recursion is stratified." Negation is the
derived emptiness test (`neg`); it is SAFE (ground args) and STRATIFIED (the negated predicate sits
in a lower stratum — here `banned` is a base fact, fully known before `ok` is derived). -/

def negDb : Db :=
  { facts := [ { rel := "person", args := ["alice"] }, { rel := "person", args := ["bob"] },
               { rel := "banned", args := ["alice"] } ],
    rules := [ { head := { pred := "ok", args := [.var 0] },
                 body := [ { pred := "person", args := [.var 0] },
                           { pred := "banned", args := [.var 0], neg := true } ], varCount := 1 } ] }
/-- Planted-false control: drop the `NOT banned` literal — admits a banned principal. -/
def negBrokenDb : Db :=
  { negDb with rules := [ { head := { pred := "ok", args := [.var 0] },
                            body := [ { pred := "person", args := [.var 0] } ], varCount := 1 } ] }

def negGoldPos  : Node (List Val) := fixNode "negation: bob (not banned) is ok" negDb "ok" [some "bob"] ["bob"] 10 (.found 10)
def negGoldExcl : Node (List Val) := fixNode "negation: alice (banned) excluded" negDb "ok" [some "alice"] ["alice"] 11 .provablyNone
def negControl  : Node (List Val) := fixNode "negation (broken: no NOT) admits alice" negBrokenDb "ok" [some "alice"] ["alice"] 11 (.found 11)
#guard negGoldPos.holds                                          -- gold: bob admitted
#guard negGoldExcl.holds                                         -- gold: alice excluded (absent, not null)
#guard (solveFix negDb "ok" [none]).length == 1                  -- invariant: ok = {bob} exactly (set)
#guard negControl.holds                                          -- control: broken rule admits banned alice

def genNegDb (seed : Nat) : Db :=
  let m := 2 + seed % 5
  let persons := (List.range m).map (fun i => ({ rel := "person", args := [nodeName i] } : Fact))
  let banned := (List.range m).filterMap (fun i =>
    if (lcg (seed + i)) % 2 == 0 then some ({ rel := "banned", args := [nodeName i] } : Fact) else none)
  { facts := persons ++ banned, rules := negDb.rules }
def negOracle (seed : Nat) : List Val :=
  let m := 2 + seed % 5
  (List.range m).filterMap (fun i => if (lcg (seed + i)) % 2 == 0 then none else some (nodeName i))
def negEng (db : Db) : List Val := (solveFix db "ok" [none]).filterMap (fun t => t[0]?)
def negFuzzGoodHyp (seed : Nat) : Bool :=
  let db := genNegDb seed
  let e := solveFix db "ok" [none]
  seteq (negEng db) (negOracle seed) && e == solveFix db "ok" [none] && e == nub e
def negFuzzControlHyp (seed : Nat) : Bool :=
  seteq (negEng { genNegDb seed with rules := negBrokenDb.rules }) (negOracle seed)
def negFuzzGood : Node Nat := fuzzNode "negation vs set-difference oracle (fuzz)" 32 negFuzzGoodHyp .provablyNone
#guard negFuzzGood.holds                                         -- fuzz: ok = persons \ banned across corpus
#guard (List.range 32).any (fun s => !(negFuzzControlHyp s))     -- control admits banned under fuzz

/-! ## FRONTIER +3 — magic-sets / goal-direction (a rule rewrite, rules-as-data)

The kernel is already goal-directed top-down; magic-sets is the dual rewrite that makes the
bottom-up fixpoint touch "only the facts reachable from the query constants" (design) — a seed fact
`m_reach(q)` plus sideways-information-passing rules, computed by the SAME `saturate`, giving the
same answers as the plain program. -/

def magicRules : List Rule :=
  [ { head := { pred := "reach", args := [.var 0, .var 1] },
      body := [ { pred := "m_reach", args := [.var 0] }, { pred := "edge", args := [.var 0, .var 1] } ],
      varCount := 2 },
    { head := { pred := "reach", args := [.var 0, .var 1] },
      body := [ { pred := "m_reach", args := [.var 0] }, { pred := "edge", args := [.var 0, .var 2] },
                { pred := "reach", args := [.var 2, .var 1] } ], varCount := 3 },
    { head := { pred := "m_reach", args := [.var 1] },
      body := [ { pred := "m_reach", args := [.var 0] }, { pred := "edge", args := [.var 0, .var 1] } ],
      varCount := 2 } ]
/-- Acyclic graph a→b→c, seeded at `a`. -/
def magicDb : Db :=
  { facts := [ { rel := "edge", args := ["a", "b"] }, { rel := "edge", args := ["b", "c"] },
               { rel := "m_reach", args := ["a"] } ], rules := magicRules }
/-- Planted-false control: the same rewrite with NO seed fact → derives nothing. -/
def magicNoSeedDb : Db := { magicDb with facts := magicDb.facts.filter (·.rel != "m_reach") }

def magicGold    : Node (List Val) := fixNode "magic-sets: a reaches c (goal-seeded)" magicDb "reach" [some "a", none] ["a", "c"] 12 (.found 12)
def magicControl : Node (List Val) := fixNode "magic-sets (broken: no seed) derives nothing" magicNoSeedDb "reach" [some "a", none] ["a", "c"] 12 .provablyNone
#guard magicGold.holds                                           -- gold: seeded reach matches the plain program
#guard seteq (solveFix magicDb "m_reach" [none]) [["a"], ["b"], ["c"]]  -- invariant: only seed-reachable materialized
#guard magicControl.holds                                        -- control: no seed, no answers

def genMagicDb (seed : Nat) : Db :=
  { facts := (genEdges (2 + seed % 4 + seed % 5) (lcg (seed + 1)) (2 + seed % 4))
               ++ [{ rel := "m_reach", args := [nodeName 0] }], rules := magicRules }
def magicFuzzGoodHyp (seed : Nat) : Bool :=
  let db := genMagicDb seed
  let e := (solveFix db "reach" [some (nodeName 0), none]).filterMap (fun t => t[1]?)
  seteq e (oraReach (genReachDb seed))
    && solveFix db "reach" [some (nodeName 0), none] == solveFix db "reach" [some (nodeName 0), none]
def magicFuzzControlHyp (seed : Nat) : Bool :=
  seteq ((solveFix { genMagicDb seed with facts := (genMagicDb seed).facts.filter (·.rel != "m_reach") }
            "reach" [some (nodeName 0), none]).filterMap (fun t => t[1]?)) (oraReach (genReachDb seed))
def magicFuzzGood : Node Nat := fuzzNode "magic-sets same answers as plain (fuzz)" 32 magicFuzzGoodHyp .provablyNone
#guard magicFuzzGood.holds                                       -- fuzz: magic answers == plain reach-from-seed
#guard (List.range 32).any (fun s => !(magicFuzzControlHyp s))   -- control (no seed) diverges

/-! ## FRONTIER +4 — semi-naive views / incremental maintenance (rules-as-data)

`saturate` IS semi-naive: each round derives only NEW facts (the delta). "Derived and materialized
relations are kept fresh by semi-naive delta maintenance … so they stay consistent like secondary
indexes." A view stays equal to the from-scratch fixpoint after a delta insert, and grows
monotonically. -/

def viewBeforeDb : Db := { facts := [{ rel := "edge", args := ["a", "b"] }], rules := reachDb.rules }
def viewAfterDb  : Db :=
  { facts := [{ rel := "edge", args := ["a", "b"] }, { rel := "edge", args := ["b", "c"] }],
    rules := reachDb.rules }

def viewGold    : Node (List Val) := fixNode "view: delta b→c propagates to reach(a,c)" viewAfterDb "reach" [some "a", none] ["a", "c"] 13 (.found 13)
def viewControl : Node (List Val) := fixNode "view (stale: delta ignored) misses reach(a,c)" viewBeforeDb "reach" [some "a", none] ["a", "c"] 13 .provablyNone
#guard viewGold.holds                                            -- gold: maintained view reflects the delta
#guard (solveFix viewBeforeDb "reach" [none]).all (solveFix viewAfterDb "reach" [none]).contains  -- invariant: monotone (view ⊆ view')
#guard viewControl.holds                                         -- control: stale view misses the delta

def genDeltaDb (seed : Nat) : Db :=
  let n := 2 + seed % 4
  let base := genEdges (n + seed % 5) (lcg (seed + 1)) n
  let d := lcg (seed + 7)
  { facts := base ++ [{ rel := "edge", args := [nodeName (d % n), nodeName ((d / n) % n)] }],
    rules := reachDb.rules }
def viewFuzzGoodHyp (seed : Nat) : Bool :=
  let after := genDeltaDb seed
  let before := genReachDb seed
  let eAfter := (solveFix after "reach" [some (nodeName 0), none]).filterMap (fun t => t[1]?)
  seteq eAfter (oraReach after)
    && (solveFix before "reach" [some (nodeName 0), none]).all
         (solveFix after "reach" [some (nodeName 0), none]).contains
def viewFuzzControlHyp (seed : Nat) : Bool :=  -- stale view (ignores the delta) vs the fresh fixpoint
  seteq ((solveFix (genReachDb seed) "reach" [some (nodeName 0), none]).filterMap (fun t => t[1]?))
        (oraReach (genDeltaDb seed))
def viewFuzzGood : Node Nat := fuzzNode "semi-naive view == from-scratch fixpoint (fuzz)" 32 viewFuzzGoodHyp .provablyNone
#guard viewFuzzGood.holds                                        -- fuzz: maintained == recomputed, monotone
#guard (List.range 32).any (fun s => !(viewFuzzControlHyp s))    -- control (stale view) diverges

/-! ## FRONTIER +5 — REBAC `check` = recursive tuple-to-userset (rules-as-data)

§"REBAC in the store": "check(subject, relation, object) evaluates … tuple-to-userset through the
same relational-logic engine, where tuple-to-userset is a recursive join over the relationship
relations." So `check` is NOT new engine code — it is the recursion primitive (+2) over the stored
relationship tuples. `alice` may view `docA` because she is a viewer of `root`, and `docA`'s folder
chain climbs to `root`. -/

def rebacDb : Db :=
  { facts := [ { rel := "parent", args := ["docA", "fold1"] },
               { rel := "parent", args := ["fold1", "root"] },
               { rel := "viewer", args := ["root", "alice"] } ],
    rules := [ { head := { pred := "can_view", args := [.var 0, .var 1] },
                 body := [ { pred := "viewer", args := [.var 1, .var 0] } ], varCount := 2 },
               { head := { pred := "can_view", args := [.var 0, .var 1] },
                 body := [ { pred := "parent",   args := [.var 1, .var 2] },
                           { pred := "can_view", args := [.var 0, .var 2] } ], varCount := 3 } ] }
/-- Planted-false control: the parent edge is climbed the WRONG way, so the folder chain never
    reaches `root` and the grant does not flow. -/
def rebacBrokenDb : Db :=
  { rebacDb with rules := [ rebacDb.rules[0]!,
    { head := { pred := "can_view", args := [.var 0, .var 1] },
      body := [ { pred := "parent",   args := [.var 2, .var 1] },   -- swapped args
                { pred := "can_view", args := [.var 0, .var 2] } ], varCount := 3 } ] }

def rebacGold    : Node (List Val) := fixNode "REBAC check: alice can_view docA (via root)" rebacDb "can_view" [some "alice", some "docA"] ["alice", "docA"] 14 (.found 14)
def rebacDeny    : Node (List Val) := fixNode "REBAC check: bob denied (absent = deny)" rebacDb "can_view" [some "bob", some "docA"] ["bob", "docA"] 15 .provablyNone
def rebacControl : Node (List Val) := fixNode "REBAC check (broken: wrong edge direction)" rebacBrokenDb "can_view" [some "alice", some "docA"] ["alice", "docA"] 14 .provablyNone
#guard rebacGold.holds                                           -- gold: ALLOW via recursive tuple-to-userset
#guard rebacDeny.holds                                           -- invariant: no path ⇒ deny (no null, just absent)
#guard rebacControl.holds                                        -- control: wrong direction fails to grant

/-- Forward group-membership reachability (self-referential grants = cycles; tests termination). -/
def rebacFwdRules : List Rule :=
  [ { head := { pred := "can", args := [.var 0, .var 2] },
      body := [ { pred := "grants", args := [.var 1, .var 2] }, { pred := "can", args := [.var 0, .var 1] } ],
      varCount := 3 } ]
def genRebacDb (seed : Nat) : Db :=
  { facts := ((genReachDb seed).facts.map (fun f => { f with rel := "grants" }))
               ++ [{ rel := "can", args := ["user", nodeName 0] }], rules := rebacFwdRules }
def rebacEng (db : Db) : List Val := (solveFix db "can" [some "user", none]).filterMap (fun t => t[1]?)
def rebacFuzzGoodHyp (seed : Nat) : Bool :=
  let db := genRebacDb seed
  seteq (rebacEng db) (nub (nodeName 0 :: oraReach (genReachDb seed)))
    && solveFix db "can" [some "user", none] == solveFix db "can" [some "user", none]
def rebacFuzzControlHyp (seed : Nat) : Bool :=  -- non-recursive grant: only the direct membership
  seteq (rebacEng { genRebacDb seed with rules := [] }) (nub (nodeName 0 :: oraReach (genReachDb seed)))
def rebacFuzzGood : Node Nat := fuzzNode "REBAC tuple-to-userset vs reachability oracle (fuzz)" 32 rebacFuzzGoodHyp .provablyNone
#guard rebacFuzzGood.holds                                       -- fuzz: membership closure terminates & matches oracle
#guard (List.range 32).any (fun s => !(rebacFuzzControlHyp s))   -- control (non-recursive grant) diverges

/-! ## FRONTIER +6 — aggregation = the kept fold builtin (NOT pure rules-as-data)

Horn-Datalog, even with stratified negation, cannot count, so a fold is genuinely irreducible and
stays a kernel builtin (`agg_count`). Each particular aggregate is still data (which fold); only the
fold step is primitive. Set-not-bag: duplicate facts are counted once. -/

def cartDb : Db :=
  { facts := [ { rel := "shopper", args := ["alice"] },
               { rel := "in_cart", args := ["alice", "item1"] },
               { rel := "in_cart", args := ["alice", "item2"] },
               { rel := "in_cart", args := ["alice", "item2"] },   -- duplicate
               { rel := "in_cart", args := ["alice", "item3"] } ],
    rules := [ { head := { pred := "cart_size", args := [.var 0, .var 1] },
                 body := [ { pred := "shopper", args := [.var 0] },
                           { pred := "agg_count", args := [.const "in_cart", .var 0, .var 1] } ],
                 varCount := 2 } ] }
/-- Planted-false control: a plain Horn rule cannot count — it binds N to an item, not the size. -/
def cartBrokenDb : Db :=
  { cartDb with rules := [ { head := { pred := "cart_size", args := [.var 0, .var 1] },
                             body := [ { pred := "in_cart", args := [.var 0, .var 1] } ], varCount := 2 } ] }

def cartGold    : Node (List Val) := fixNode "aggregation: alice cart_size = 3 (dedup)" cartDb "cart_size" [some "alice", none] ["alice", "3"] 16 (.found 16)
def cartControl : Node (List Val) := fixNode "aggregation (broken: Horn cannot count)" cartBrokenDb "cart_size" [some "alice", none] ["alice", "3"] 16 .provablyNone
#guard cartGold.holds                                            -- gold: fold yields the count "3"
#guard (solveFix cartDb "cart_size" [some "alice", none]).contains ["alice", "3"]  -- invariant: set-not-bag (dup not counted)
#guard cartControl.holds                                         -- control: plain Horn yields items, not a count

def genCartDb (seed : Nat) : Db :=
  let m := 2 + seed % 5
  let items := (List.range (m + seed % 4)).map (fun i =>
    ({ rel := "in_cart", args := ["alice", nodeName ((lcg (seed + i)) % m)] } : Fact))
  { facts := { rel := "shopper", args := ["alice"] } :: items, rules := cartDb.rules }
def cartOracle (seed : Nat) : Nat :=
  (nub (((genCartDb seed).facts.filter (·.rel == "in_cart")).filterMap (fun f => f.args[1]?))).length
def cartEng (db : Db) : Val :=
  ((solveFix db "cart_size" [some "alice", none]).head?.bind (fun t => t[1]?)).getD "?"
def cartFuzzGoodHyp (seed : Nat) : Bool :=
  let db := genCartDb seed
  cartEng db == toString (cartOracle seed) && cartEng db == cartEng db
def cartFuzzControlHyp (seed : Nat) : Bool :=
  (solveFix { genCartDb seed with rules := cartBrokenDb.rules } "cart_size" [some "alice", none]).contains
    ["alice", toString (cartOracle seed)]
def cartFuzzGood : Node Nat := fuzzNode "aggregation vs distinct-count oracle (fuzz)" 32 cartFuzzGoodHyp .provablyNone
#guard cartFuzzGood.holds                                        -- fuzz: fold == distinct count, dedup stable
#guard (List.range 32).any (fun s => !(cartFuzzControlHyp s))    -- control (Horn passthrough) never counts

/-- Every gold / control / fuzz node, for the `relengine-witnesses` executable. -/
def queryNodes : List (Node (List Val)) :=
  [ k2Gold, k3Gold, ctypeGold, ctypeControl, reachGold, reachControl,
    negGoldPos, negGoldExcl, negControl, magicGold, magicControl, viewGold, viewControl,
    rebacGold, rebacDeny, rebacControl, cartGold, cartControl ]
def fuzzNodes : List (Node Nat) :=
  [ recFuzzGood, negFuzzGood, magicFuzzGood, viewFuzzGood, rebacFuzzGood, cartFuzzGood ]

end Hidama.RelEngine
