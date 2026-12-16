import Hidama.Kanren
/-!
# hidama — the read requests of the logic API, version 1

`query` and `resume` of `docs/design/ecto-wire-v1.md` over the kernel: options, the snapshot, parsing,
and paging (drop, the answers already sent, the page size within `take`, and a peek for `more`).
A commit is the store's, so `answer` leaves it to the store.
-/
namespace Hidama.LogicRequests

open Hidama.TupleCodec Hidama.Kanren

def answers (rows : List (List Element)) : List Element := [.string "answers", .nested (rows.map .nested)]
def more (continuation : Element) : List Element := [.string "more", continuation]
def done (readVersion : Nat) : List Element := [.string "done", .integer readVersion]
def error (code : String) (detail : List Element) : List Element := [.string "error", .string code, .nested detail]

def failure (reason : Failure) : List (List Element) := [error reason.code reason.detail]

def version : Nat := 1
def defaultLimit : Nat := 1000

/-- A store's versions as the read requests see them. -/
structure Database where
  latest : Nat
  /-- Tabling's order: reversed only to check that answers do not depend on it. -/
  reversed : Bool := false
  /-- The reads of one space at one version, or none once that version is gone. -/
  readAt : Nat → Option (Nat → RangeRead)

/-- The first of each option counts. -/
structure Options where
  limit : Option Nat := none
  fuel : Option Nat := none
  drop : Option Nat := none
  take : Option Nat := none
  readVersion : Option Nat := none

def parseOption (options : Options) : Element → Except Failure Options
  | .nested [.string name, value] =>
      match name, value with
      | "limit", .integer (.ofNat (count + 1)) => pure { options with limit := options.limit <|> some (count + 1) }
      | "fuel", .integer (.ofNat fuel) => pure { options with fuel := options.fuel <|> some fuel }
      | "drop", .integer (.ofNat count) => pure { options with drop := options.drop <|> some count }
      | "take", .integer (.ofNat count) => pure { options with take := options.take <|> some count }
      | "read_version", .integer (.ofNat readVersion) =>
          pure { options with readVersion := options.readVersion <|> some readVersion }
      | _, _ => throw { code := "unsupported", detail := [.string name] }
  | _ => throw malformed

/-- Relations up to 0 are catalogued in space 0; the meta relation 0 always is. -/
def catalogued (reads : Nat → RangeRead) (space : Nat) (relation : Int) : Bool :=
  let catalogSpace := if relation ≤ 0 then 0 else space
  relation == 0 || !(reads catalogSpace 0 [.integer relation]).isEmpty

/-- One page: skip the dropped and the sent answers, take up to the page size within `take`, and peek
one more to choose `more` or `done`. -/
def page (read : RangeRead) (variables : Nat) (goal : Goal) (projection : List Pattern) (options : Options)
    (readVersion sent : Nat) (request : List Element) (reversed : Bool) : List (List Element) :=
  let limit := options.limit.getD defaultLimit
  let pageSize := match options.take with
    | none => limit
    | some take => min limit (take - sent)
  let evaluation : Kernel (Except String (List State × Bool)) := do
    let stream ← run read variables goal
    let afterSkipped ← match ← Kanren.take (some (options.drop.getD 0 + sent)) stream with
      | .ok (_, rest) => pure rest
      | .error reason => return .error reason
    match ← Kanren.take (some pageSize) afterSkipped with
    | .error reason => pure (.error reason)
    | .ok (states, afterPage) =>
        match options.take with
        -- Once `take` answers are out the query is done, whatever the goal still holds.
        | some take => if sent + states.length ≥ take then return .ok (states, false) else peek states afterPage
        | none => peek states afterPage
  match evaluation.run' { fuel := options.fuel.getD defaultFuel, reversed } with
  | .error reason => failure { code := reason }
  | .ok (states, hasMore) =>
      let rows := states.map fun state => reify variables state projection
      let terminal :=
        if hasMore then more (.nested [.nested request, .integer readVersion, .integer (sent + states.length)])
        else done readVersion
      (if rows.isEmpty then [] else [answers rows]) ++ [terminal]
where
  peek (states : List State) (stream : AnswerStream) : Kernel (Except String (List State × Bool)) := do
    match ← Kanren.take (some 1) stream with
    | .error reason => pure (.error reason)
    | .ok (peeked, _) => pure (.ok (states, !peeked.isEmpty))

def evaluate (database : Database) (readVersion : Option Nat) (fields request : List Element) (sent : Nat) :
    List (List Element) :=
  match fields with
  | [.integer (.ofNat space), .integer (.ofNat variables), goal, .nested projection, .nested options] =>
      let prepared : Except Failure (List (List Element)) := do
        let parsed ← options.foldlM parseOption {}
        let atVersion := readVersion <|> parsed.readVersion |>.getD database.latest
        let some reads := database.readAt atVersion | throw { code := "transaction_too_old" }
        let parsedGoal ← parseGoal (catalogued reads space) variables goal
        let parsedProjection ← parseTerms variables projection
        pure (page (reads space) variables parsedGoal parsedProjection parsed atVersion sent request database.reversed)
      match prepared with
      | .ok responses => responses
      | .error reason => failure reason
  | _ => failure malformed

/-- The responses to one read request, or none for a commit, which the store answers. -/
def answer (database : Database) : List Element → Option (List (List Element))
  | request@(.string kind :: .integer requestVersion :: rest) =>
      match requestVersion, kind, rest with
      | 1, "query", fields => some (evaluate database none fields request 0)
      | 1, "resume", [.nested [.nested query@(_ :: .integer 1 :: fields), .integer (.ofNat readVersion),
          .integer (.ofNat sent)]] => some (evaluate database (some readVersion) fields query sent)
      | 1, "resume", _ => some (failure malformed)
      | 1, "commit", _ => none
      | 1, other, _ => some (failure { code := "unsupported", detail := [.string other] })
      | _, _, _ => some (failure { code := "unsupported_version", detail := [.integer version] })
  | _ => some (failure malformed)

end Hidama.LogicRequests
