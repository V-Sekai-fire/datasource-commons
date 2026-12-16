import Hidama.Storage
import Hidama.Tuple
import Hidama.RelEngine
/-!
# hidama — the guarded-commit write form

The logic language has one write form: a guard query over tracked reads, then a fact delta, committed
by `Storage.Txn.commit` against the live store. `Storage` is used as it stands. Its commit validates
the read set by value, so every key the guard can depend on is read with `Txn.read`, never with the
untracked `getRange`.

A `Program` is data: a schema that maps each stored relation to one key per island, rules, and seed
facts. `begin` evaluates, in order, the footprint `read(R, I)`, the tracked reads, the guard `ok(I)`,
and the delta (`retract_R(I)`, then `assert_R(args)`). Every query runs on the maximal `RelEngine`
(facts ∪ rules). A query that spends its whole fuel budget is reported, never truncated silently.

Keys and values go through `TupleCodec.encode`/`decode` only, so a change of the tuple byte layout
changes no statement here.
-/
namespace Hidama.System

open Hidama.Storage (Store Txn txnBegin)
open Hidama.RelEngine (Fact Rule Db Term Literal evalGoal nub)

/-! ## Rules with named variables -/

/-- Prolog convention: an argument that starts with an upper-case letter is a variable. -/
def isVariableName (name : String) : Bool := name.front.isUpper

/-- A literal written with named variables. -/
structure Atom where
  pred    : String
  args    : List String
  negated : Bool := false

def positive (pred : String) (args : List String) : Atom := { pred, args }
def negative (pred : String) (args : List String) : Atom := { pred, args, negated := true }

def variableNames (atoms : List Atom) : List String :=
  atoms.foldl (fun names atom => atom.args.foldl (fun known arg =>
    if isVariableName arg && !known.contains arg then known ++ [arg] else known) names) []

def toTerm (names : List String) (arg : String) : Term :=
  if isVariableName arg then .var (names.idxOf arg) else .const arg

def toLiteral (names : List String) (atom : Atom) : Literal :=
  { pred := atom.pred, args := atom.args.map (toTerm names), neg := atom.negated }

/-- `head :- body`, compiled to the engine's indexed variable slots. -/
def clause (head : Atom) (body : List Atom) : Rule :=
  let names := variableNames (head :: body)
  { head := toLiteral names head, body := body.map (toLiteral names), varCount := names.length }

def fact (rel : String) (args : List String) : Fact := { rel, args }

/-! ## Stored relations -/

/-- A stored relation. Its first argument is the island: one key per island per relation. -/
structure Schema where
  rel   : String
  arity : Nat
  deriving Repr, DecidableEq

def bytesOf (text : String) : List UInt8 := text.toUTF8.toList

def textOf (bytes : List UInt8) : Option String := String.fromUTF8? (ByteArray.mk bytes.toArray)

/-- The one place a key is built. -/
def Schema.key (schema : Schema) (island : String) : Hidama.Key :=
  TupleCodec.encode [bytesOf schema.rel, bytesOf island]

def Schema.encode (schema : Schema) (args : List String) : Hidama.Key × Hidama.Val :=
  (schema.key (args.headD ""), TupleCodec.encode ((args.drop 1).map bytesOf))

def Schema.decode (schema : Schema) (island : String) (value : Hidama.Val) : Option Fact := do
  let parts ← TupleCodec.decode value
  let texts ← parts.mapM textOf
  pure { rel := schema.rel, args := island :: texts }

/-- A write-form program: stored relations, rules and seed facts, all data. -/
structure Program where
  schema : List Schema
  rules  : List Rule
  seed   : List Fact

/-- Write facts into a store through the schema (initial stores and the fold codec). -/
def storeOfFacts (schema : List Schema) (facts : List Fact) : Store :=
  facts.foldl (fun store stored =>
    match schema.find? (·.rel == stored.rel) with
    | some relation => let (key, value) := relation.encode stored.args; Storage.Store.set store key value
    | none => store) []

/-- The island's stored facts, read for inspection (untracked; no transaction). -/
def islandFacts (schema : List Schema) (store : Store) (island : String) : List Fact :=
  schema.filterMap fun relation =>
    (Storage.Store.get store (relation.key island)).bind (relation.decode island)

/-! ## The write form -/

def queryFuel : Nat := 4000

/-- Every solution of `pred`, or `none` when the query spent its whole fuel budget. -/
def queryAll (db : Db) (pred : String) (arity : Nat) : Option (List (List String)) :=
  let (solutions, remaining) := evalGoal db pred (List.replicate arity none) true queryFuel
  if remaining == 0 then none else some (nub solutions)

inductive Begin where
  /-- The guard failed; `snapshot` is what the tracked reads saw. -/
  | denied (snapshot : List Fact)
  /-- The guard passed; `txn` holds the tracked reads and the delta, ready for `Txn.commit`. -/
  | ready (txn : Txn) (snapshot : List Fact)
  | exhausted (query : String)

/-- Footprint, tracked reads, guard, delta. The commit is `Txn.commit`, unchanged. -/
def begin (program : Program) (request : List Fact) (live : Store) : Begin := Id.run do
  let base : Db := { facts := program.seed ++ request, rules := program.rules }
  let some footprint := queryAll base "read" 2 | return .exhausted "read"
  let mut txn := txnBegin live
  let mut snapshot : List Fact := []
  for row in footprint do
    match row, program.schema.find? (fun relation => relation.rel == row.headD "") with
    | [_, island], some relation =>
      let (value, tracked) := txn.read (relation.key island)
      txn := tracked
      match value with
      | some bytes =>
        match relation.decode island bytes with
        | some decoded => snapshot := snapshot ++ [decoded]
        | none => return .exhausted s!"decode {relation.rel}"
      | none => pure ()
    | _, _ => pure ()
  let db : Db := { base with facts := base.facts ++ snapshot }
  let some allowed := queryAll db "ok" 1 | return .exhausted "ok"
  if allowed.isEmpty then return .denied snapshot
  for relation in program.schema do
    let some rows := queryAll db s!"retract_{relation.rel}" 1
      | return .exhausted s!"retract_{relation.rel}"
    for row in rows do
      txn := txn.clear (relation.key (row.headD ""))
  for relation in program.schema do
    let some rows := queryAll db s!"assert_{relation.rel}" relation.arity
      | return .exhausted s!"assert_{relation.rel}"
    for row in rows do
      let (key, value) := relation.encode row
      txn := txn.set key value
  return .ready txn snapshot

/-- Untracked variant for the planted-false control: same guard and delta, empty read set, so the
    commit cannot see that its snapshot went stale. -/
def beginUntracked (program : Program) (request : List Fact) (live : Store) : Begin :=
  match begin program request live with
  | .ready txn snapshot => .ready { txn with readSet := [] } snapshot
  | other => other

end Hidama.System
