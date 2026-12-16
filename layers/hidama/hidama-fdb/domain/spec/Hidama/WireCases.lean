import Hidama.LogicRequests
/-!
# hidama — the golden exchanges of the logic API over HTTP/3, version 1

The requests and responses of `docs/design/ecto-wire-v1.md`, as tuples. `lake exe wire-corpus` packs
them into `corpus/wire-v1.txt`. A query's or a resume's responses are not written here: `WireReplay`
computes them with the kernel (`Hidama/Kanren.lean`, V-Sekai-fire/hidama-netphysd#57) over the rows the
commits before it wrote. A commit's response is written by hand, because commits are the store's.
Versions are a fresh store's: 0 after a reset, one more per commit.
-/
namespace Hidama.WireCases

open Hidama.TupleCodec
open Hidama.LogicRequests (error)

def text (value : String) : Element := .string value
def int (value : Int) : Element := .integer value
def tuple (elements : List Element) : Element := .nested elements

/-! ## Terms -/

def atom (element : Element) : Element := tuple [int 0, element]
def var (level : Nat) : Element := tuple [int 1, int level]
def pair (car cdr : Element) : Element := tuple [int 2, car, cdr]
def number (value : Int) : Element := atom (int value)

/-! ## Goals -/

def unify (left right : Element) : Element := tuple [text "==", left, right]
def fresh (count : Nat) (goal : Element) : Element := tuple [text "fresh", int count, goal]
def conj (goals : List Element) : Element := tuple (text "conj" :: goals)
def disj (goals : List Element) : Element := tuple (text "disj" :: goals)
def relation (id : Int) (keys values : List Element) : Element :=
  tuple [text "relation", int id, tuple keys, tuple values]
def negation (goal : Element) : Element := tuple [text "not", goal]
def compare (operator : String) (left right : Element) : Element :=
  tuple [text "compare", text operator, left, right]
def collect (count : Nat) (template goal list : Element) : Element :=
  tuple [text "collect", int count, template, goal, list]

/-- The list `t₁ :: t₂ :: … :: ()` as pairs. -/
def termList : List Element → Element
  | [] => atom (tuple [])
  | term :: rest => pair term (termList rest)

/-! ## Requests -/

def query (space variables : Nat) (goal : Element) (projection : List Element)
    (options : List Element) : List Element :=
  [text "query", int 1, int space, int variables, goal, tuple projection, tuple options]

def option (name : String) (value : Int) : Element := tuple [text name, int value]

def resume (continuation : Element) : List Element := [text "resume", int 1, continuation]

def commit (space variables : Nat) (options checks operations : List Element) : List Element :=
  [text "commit", int 1, int space, int variables, tuple options, tuple checks, tuple operations]

def check (kind : String) (goal : Element) : Element := tuple [text kind, goal]
def assert (id : Int) (keys values : List Element) : Element :=
  tuple [text "assert", int id, tuple keys, tuple values]
def retract (id : Int) (keys : List Element) : Element := tuple [text "retract", int id, tuple keys]
def retractPrefix (id : Int) (keyPrefix : List Element) : Element :=
  tuple [text "retract_prefix", int id, tuple keyPrefix]
def allocate (level : Nat) (id : Int) : Element := tuple [text "allocate", int level, int id]

/-! ## Responses -/

def committed (version : Nat) (allocated : List Element) : List Element :=
  [text "committed", int version, tuple allocated]

/-! ## The exchanges -/

inductive Step where
  | reset (name : String)
  | exchange (name : String) (request : List Element) (responses : List (List Element))
  /-- A request whose responses the kernel computes. -/
  | computed (name : String) (request : List Element)
  /-- A request frame whose payload is these raw bytes, not a packed request. -/
  | raw (name : String) (payload : List UInt8) (responses : List (List Element))

def space : Nat := 7
def greeting : Int := 1

def column (name : String) (family : TypeFamily) : Element := tuple [text name, int family.code]

def greetingSchema : Element :=
  assert 0 [number greeting, number 0]
    [atom (text "greeting"), atom (tuple [column "id" .integer]), atom (tuple [column "count" .integer])]

def scan : Element := relation greeting [var 0] [var 1]

def scanQuery (options : List Element) : List Element := query space 2 scan [var 0, var 1] options

def ruleRelation : Int := -1
def subgroup : Int := 2
def grant : Int := 3
def member : Int := 4
def canRead : Int := 6
def lonely : Int := 7
def posts : Int := 1
def postTitles : Int := 2

def schemaRow (id : Int) (name : String) (keys values : List Element) : Element :=
  assert 0 [number id, number 0] [atom (text name), atom (tuple keys), atom (tuple values)]

def ruleSchema : Element :=
  schemaRow ruleRelation "rule" [column "relation" .integer, column "clause" .integer]
    [column "variables" .integer, column "head" .nested, column "body" .nested]

def pairColumns (first second : String) (secondFamily : TypeFamily) : List Element :=
  [column first .integer, column second secondFamily]

def rebacSchemas : List Element := [
  schemaRow subgroup "subgroup" (pairColumns "group" "parent" .integer) [],
  schemaRow grant "grant" (pairColumns "group" "object" .string) [],
  schemaRow member "member" (pairColumns "user" "group" .integer) [],
  schemaRow canRead "can_read" (pairColumns "user" "object" .string) [],
  schemaRow lonely "lonely" [column "group" .integer] []
]

/-- Spike 5021's fixture: a direct membership, and a subgroup graph with a cycle 10 → 20 → 30 → 10. -/
def rebacFacts : List Element := [
  assert member [number 1, number 10] [],
  assert subgroup [number 10, number 20] [],
  assert subgroup [number 20, number 30] [],
  assert subgroup [number 30, number 10] [],
  assert grant [number 10, atom (text "memo")] [],
  assert grant [number 30, atom (text "doc")] []
]

def ruleRow (id : Int) (clause variables : Nat) (head : List Element) (body : Element) : Element :=
  assert ruleRelation [number id, number clause] [atom (int variables), atom (tuple head), atom body]

/-- Spike 5021's rules as written: `member` is left-recursive, and terminates only by tabling. -/
def rebacRules : List Element := [
  ruleRow member 0 3 [var 0, var 1] (conj [relation member [var 0, var 2] [], relation subgroup [var 2, var 1] []]),
  ruleRow canRead 0 3 [var 0, var 1] (conj [relation member [var 0, var 2] [], relation grant [var 2, var 1] []]),
  -- Recursion through negation: no stratum can hold it.
  ruleRow lonely 0 2 [var 0] (conj [relation subgroup [var 0, var 1] [], negation (relation lonely [var 1] [])])
]


def steps : List Step := [
  .reset "a fresh store holds only the root schema row",
  .exchange "a schema row catalogues relation 1, greeting: key id integer, value count integer"
    (commit space 0 [] [] [greetingSchema]) [committed 1 []],
  .exchange "two rows in one commit"
    (commit space 0 [] [] [assert greeting [number 1] [number 42], assert greeting [number 2] [number 7]])
    [committed 2 []],
  .computed "a relation goal with free keys reads the relation in key order"
    (scanQuery []),
  .computed "a bound key is a point read"
    (query space 1 (relation greeting [number 1] [var 0]) [var 0] []),
  .computed "a full page ends with more and a continuation"
    (scanQuery [option "limit" 1]),
  .computed "resume skips the answers already sent, at the first page's read version"
    (resume (tuple [tuple (scanQuery [option "limit" 1]), int 2, int 1])),
  .computed "disj interleaves: the relation goal suspends, so the unification answers first"
    (query space 1 (disj [relation greeting [var 0] [number 42], unify (var 0) (number 5)]) [var 0] []),
  .computed "conj joins a relation goal with a comparison of ground atoms"
    (query space 2 (conj [scan, compare ">" (var 1) (number 10)]) [var 0, var 1] []),
  .computed "not succeeds when its goal has no answer"
    (query space 2 (conj [scan, negation (unify (var 1) (number 42))]) [var 0, var 1] []),
  .computed "fresh binds the next level; a pair and an unbound variable reify"
    (query space 2 (fresh 1 (conj [unify (var 2) (atom (text "x")), unify (var 0) (pair (var 2) (var 1))]))
      [var 0] []),
  .computed "collect gathers a template over every answer, in answer order, into one list"
    (query space 1 (collect 2 (pair (var 1) (var 2)) (relation greeting [var 1] [var 2]) (var 0)) [var 0] []),
  .computed "drop and take cut the answer stream (Ecto offset and limit)"
    (scanQuery [option "drop" 1, option "take" 1]),
  .computed "collect over a stream the fuel cannot finish is an error, never a partial list"
    (query space 1 (collect 2 (var 1) (relation greeting [var 1] [var 2]) (var 0)) [var 0] [option "fuel" 0]),
  .computed "no fuel: the first suspension cannot be forced"
    (scanQuery [option "fuel" 0]),
  .computed "a relation with no schema row"
    (query space 1 (relation 9 [var 0] []) [var 0] []),
  .computed "a comparison of an unbound variable"
    (query space 2 (compare "<" (var 0) (var 1)) [] []),
  .computed "a variable outside its scope"
    (query space 1 (unify (var 1) (number 1)) [var 0] []),
  .raw "a frame that does not unpack" [0x02, 0x71] [error "malformed" []],
  .computed "a tuple that is not a request"
    [text "query"],
  .computed "a version the server does not speak"
    [text "query", int 2],
  .computed "subscribe is reserved"
    [text "subscribe", int 1],
  .computed "a goal the server does not have"
    (query space 0 (tuple [text "aggregate"]) [] []),
  .exchange "a none check with an answer fails, and the commit writes nothing"
    (commit space 0 [] [check "none" (fresh 1 (relation greeting [number 1] [var 0]))]
      [assert greeting [number 1] [number 0]])
    [error "check_failed" [int 0]],
  .exchange "a some check with an answer passes"
    (commit space 0 [] [check "some" (fresh 1 (relation greeting [number 1] [var 0]))]
      [assert greeting [number 1] [number 43]])
    [committed 3 []],
  .exchange "a read-conflict range written after the read version is a conflict"
    (commit space 0 [option "read_version" 2] [check "reads" (fresh 1 (relation greeting [number 1] [var 0]))]
      [assert greeting [number 2] [number 8]])
    [error "conflict" []],
  .exchange "allocate binds one more than the largest key"
    (commit space 1 [] [] [allocate 0 greeting, assert greeting [var 0] [number 5]]) [committed 4 [int 3]],
  .computed "a query reads at an older read version"
    (scanQuery [option "read_version" 2]),
  .computed "the latest version holds the later writes"
    (scanQuery []),
  .exchange "retract clears one row" (commit space 0 [] [] [retract greeting [number 3]]) [committed 5 []],
  .exchange "a row that does not fit the layout"
    (commit space 0 [] [] [assert greeting [atom (text "x")] [number 1]]) [error "nonconforming" [int 1]],
  .exchange "a new version that changes the key columns"
    (commit space 0 [] []
      [assert 0 [number greeting, number 1]
        [atom (text "greeting"), atom (tuple [column "id" .string]), atom (tuple [column "count" .integer])]])
    [error "catalog_refused" [int 1, int 1]],
  .exchange "a schema row cannot be retracted"
    (commit space 0 [] [] [retract 0 [number greeting, number 0]]) [error "catalog_refused" [int 1, int 0]],
  .exchange "an operation term that is not ground"
    (commit space 1 [] [] [assert greeting [var 0] [number 1]]) [error "instantiation" []],
  .exchange "retract_prefix with an empty prefix clears the relation"
    (commit space 0 [] [] [retractPrefix greeting []]) [committed 6 []],
  .computed "an empty relation: no answers frame, only done"
    (scanQuery []),
  .reset "rules: a derived relation is clauses in the pinned rule relation, and a query calls it like a fact",
  .exchange "the rule relation (-1) is catalogued in space 0"
    (commit 0 0 [] [] [ruleSchema]) [committed 1 []],
  .exchange "facts and rules in one commit: member and can_read over direct, subgroup and grant"
    (commit space 0 [] [] (rebacSchemas ++ rebacFacts ++ rebacRules)) [committed 2 []],
  .computed "left recursion over a cyclic graph terminates by tabling: member reaches every group once"
    (query space 1 (relation member [number 1, var 0] []) [var 0] []),
  .computed "a tabled call answers in tuple order of its arguments: can_read joins member and grant"
    (query space 1 (relation canRead [number 1, var 0] []) [var 0] []),
  .computed "a call variant with both arguments free saturates the whole relation"
    (query space 2 (relation member [var 0, var 1] []) [var 0, var 1] []),
  .computed "the deny verdict: a user in no group reads nothing"
    (query space 1 (relation canRead [number 2, var 0] []) [var 0] []),
  .computed "recursion through negation is refused, not looped"
    (query space 1 (relation lonely [var 0] []) [var 0] []),
  .exchange "a clause whose body uses a variable beyond its count is refused"
    (commit space 0 [] [] [ruleRow member 2 1 [var 0, var 0] (relation subgroup [var 0, var 1] [])])
    [error "nonconforming" [int (-1)]],
  .reset "nil is an absent row: a nullable column is its own relation keyed by the table's key",
  .exchange "a table's base relation and its nullable column's relation, catalogued in one commit"
    (commit space 0 [] [] [
      schemaRow posts "posts" [column "id" .integer] [column "visits" .integer],
      schemaRow postTitles "posts/title" [column "id" .integer] [column "title" .string]])
    [committed 1 []],
  .exchange "post 1 has a title, post 2 has none: no row for it, not a null"
    (commit space 0 [] [] [
      assert posts [number 1] [number 3],
      assert postTitles [number 1] [atom (text "hello")],
      assert posts [number 2] [number 5]])
    [committed 2 []],
  .computed "reading the column: its row, or not one; an absent title stays an unbound variable"
    (query space 4 (conj [relation posts [var 0] [var 1],
        disj [relation postTitles [var 0] [var 2], negation (fresh 1 (relation postTitles [var 0] [var 3]))]])
      [var 0, var 1, var 2] []),
  .computed "is_nil is the not branch alone"
    (query space 2 (conj [relation posts [var 0] [var 1], negation (fresh 1 (relation postTitles [var 0] [var 2]))])
      [var 0] [])
]

/-! ## Tabling's order gate

Not in the corpus: `wire-corpus` replays these twice, deriving variants and clauses forward and then in
reverse, and fails if any answer differs. A parallel fixpoint must pass the same gate. -/

def reach : Int := 8

/-- Three clauses for one relation, so the order they are applied in can show. -/
def orderSteps : List Step := [
  .reset "tabling's answers do not depend on the order variants and clauses are derived in",
  .exchange "the subgroup graph and reach: a base clause, a left-recursive one and a reflexive one"
    (commit space 0 [] [] (rebacSchemas ++ [schemaRow reach "reach" (pairColumns "group" "ancestor" .integer) []]
      ++ rebacFacts ++ [
        ruleRow reach 0 2 [var 0, var 1] (relation subgroup [var 0, var 1] []),
        ruleRow reach 1 3 [var 0, var 1] (conj [relation reach [var 0, var 2] [], relation subgroup [var 2, var 1] []]),
        ruleRow reach 2 2 [var 0, var 0] (relation subgroup [var 0, var 1] [])]))
    [committed 1 []],
  .computed "reach from one group" (query space 1 (relation reach [number 20, var 0] []) [var 0] []),
  .computed "reach between every pair" (query space 2 (relation reach [var 0, var 1] []) [var 0, var 1] []),
  .computed "member through reach's table, in a lower stratum"
    (query space 1 (conj [relation member [number 1, var 0] [], negation (relation reach [var 0, number 99] [])])
      [var 0] [])
]

end Hidama.WireCases
