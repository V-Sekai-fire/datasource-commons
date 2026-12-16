import Hidama.Tuple
import Std.Data.HashMap
/-!
# hidama — the microKanren kernel of the logic API, version 1

The evaluator of `docs/design/ecto-wire-v1.md` (V-Sekai-fire/hidama-netphysd#57): microKanren (Hemann and
Friedman 2013) over interleaving streams, with tabling, `not` and `collect` in strata, and fuel spent per
forced suspension. It reads the store only through `RangeRead`, the rows of one key range, so a server
gives it FDB range reads and the wire corpus gives it a list of rows.

A stream is empty, an answer before the rest, a suspension, or a failure that ends every stream it
reaches. Suspensions sit at `relation` and `fresh`. The tables, the stratum and the fuel are the
`Machine`, threaded through every step, so the kernel is a pure function of the reads.
-/
namespace Hidama.Kanren

open Hidama.TupleCodec

/-- The pinned relation of rule rows: key `(relation, clause)`, value `(variables, head, body)`. -/
def ruleRelation : Int := -1
def defaultFuel : Nat := 10000000

inductive Term where
  | atom (element : Element)
  | var (id : Nat)
  | pair (car cdr : Term)
  deriving BEq, Inhabited

/-- A parsed wire term: variables are de Bruijn levels until a goal runs. -/
inductive Pattern where
  | atom (element : Element)
  | level (index : Nat)
  | pair (car cdr : Pattern)
  | term (value : Term)
  deriving Inhabited

inductive Operator where
  | less | lessOrEqual | greater | greaterOrEqual | notEqual
  deriving Inhabited

inductive Goal where
  | unify (left right : Pattern)
  | fresh (count : Nat) (body : Goal)
  | conj (goals : List Goal)
  | disj (goals : List Goal)
  | relation (id : Int) (keys values : List Pattern)
  | negation (body : Goal)
  | compare (operator : Operator) (left right : Pattern)
  | collect (count : Nat) (template : Pattern) (body : Goal) (list : Pattern)
  /-- A stored rule as a goal over a call's arguments. -/
  | clause (variables : Nat) (head : List Pattern) (arguments : List Term) (body : Goal)
  deriving Inhabited

structure Failure where
  code : String
  detail : List Element := []
  deriving Inhabited

/-- One stored row: its key columns and its value columns. -/
abbrev Row := List Element × List Element

/-- The rows of `relation` whose key starts with `keyPrefix`, in key order: the kernel's only read. -/
abbrev RangeRead := Int → List Element → List Row

/-! ## Parsing wire goals -/

def Operator.ofName? : String → Option Operator
  | "<" => some .less
  | "<=" => some .lessOrEqual
  | ">" => some .greater
  | ">=" => some .greaterOrEqual
  | "!=" => some .notEqual
  | _ => none

def goalTags : List String := ["==", "fresh", "conj", "disj", "relation", "not", "compare", "collect"]

def malformed : Failure := { code := "malformed" }

partial def parseTerm (depth : Nat) : Element → Except Failure Pattern
  | .nested [.integer 0, element] => pure (.atom element)
  | .nested [.integer 1, .integer level] =>
      match level with
      | .ofNat index => if index < depth then pure (.level index) else throw malformed
      | .negSucc _ => throw malformed
  | .nested [.integer 2, car, cdr] => return .pair (← parseTerm depth car) (← parseTerm depth cdr)
  | _ => throw malformed

def parseTerms (depth : Nat) (terms : List Element) : Except Failure (List Pattern) :=
  terms.mapM (parseTerm depth)

/-- Checks a wire goal at `depth` variables in scope, and that every relation it names is catalogued. -/
partial def parseGoal (catalogued : Int → Bool) (depth : Nat) : Element → Except Failure Goal
  | .nested (.string tag :: arguments) =>
      match tag, arguments with
      | "==", [left, right] => return .unify (← parseTerm depth left) (← parseTerm depth right)
      | "fresh", [.integer (.ofNat count), body] => return .fresh count (← parseGoal catalogued (depth + count) body)
      | "conj", goals => return .conj (← goals.mapM (parseGoal catalogued depth))
      | "disj", goals => return .disj (← goals.mapM (parseGoal catalogued depth))
      | "relation", [.integer id, .nested keys, .nested values] => do
          unless catalogued id do throw { code := "unknown_relation", detail := [.integer id] }
          return .relation id (← parseTerms depth keys) (← parseTerms depth values)
      | "not", [body] => return .negation (← parseGoal catalogued depth body)
      | "compare", [.string name, left, right] =>
          match Operator.ofName? name with
          | some operator => return .compare operator (← parseTerm depth left) (← parseTerm depth right)
          | none => throw malformed
      | "collect", [.integer (.ofNat count), template, body, list] =>
          return .collect count (← parseTerm (depth + count) template)
            (← parseGoal catalogued (depth + count) body) (← parseTerm depth list)
      | other, _ =>
          if goalTags.contains other then throw malformed
          else throw { code := "unsupported", detail := [.string other] }
  | _ => throw malformed

/-! ## Terms and substitutions -/

abbrev Substitution := Std.HashMap Nat Term

structure State where
  substitution : Substitution
  /-- The next fresh variable. -/
  counter : Nat
  deriving Inhabited

partial def walk (substitution : Substitution) : Term → Term
  | .var id =>
      match substitution.get? id with
      | some bound => walk substitution bound
      | none => .var id
  | term => term

partial def walkDeep (substitution : Substitution) (term : Term) : Term :=
  match walk substitution term with
  | .pair car cdr => .pair (walkDeep substitution car) (walkDeep substitution cdr)
  | other => other

partial def resolve (levels : List Nat) : Pattern → Term
  | .atom element => .atom element
  | .level index => .var (levels.getD index 0)
  | .pair car cdr => .pair (resolve levels car) (resolve levels cdr)
  | .term value => value

mutual
  partial def unify (substitution : Substitution) (left right : Term) : Option Substitution :=
    let left := walk substitution left
    let right := walk substitution right
    if left == right then some substitution
    else
      match left, right with
      | .var id, other => some (substitution.insert id other)
      | other, .var id => some (substitution.insert id other)
      | .pair leftCar leftCdr, .pair rightCar rightCdr =>
          unifyAll substitution [leftCar, leftCdr] [rightCar, rightCdr]
      -- Atoms are equal when their packed bytes are, so 1 and 1.0 never unify.
      | .atom leftElement, .atom rightElement =>
          if pack [leftElement] == pack [rightElement] then some substitution else none
      | _, _ => none

  partial def unifyAll (substitution : Substitution) : List Term → List Term → Option Substitution
    | [], [] => some substitution
    | left :: lefts, right :: rights =>
        match unify substitution left right with
        | some extended => unifyAll extended lefts rights
        | none => none
    | _, _ => none
end

partial def ground : Term → Bool
  | .atom _ => true
  | .pair car cdr => ground car && ground cdr
  | .var _ => false

/-- A term on the wire: unbound variables become `(1, k)` numbered by first appearance in `names`. -/
partial def toWire (names : List Nat) : Term → Element × List Nat
  | .atom element => (.nested [.integer 0, element], names)
  | .var id =>
      match names.idxOf? id with
      | some index => (.nested [.integer 1, .integer index], names)
      | none => (.nested [.integer 1, .integer names.length], names ++ [id])
  | .pair car cdr =>
      let (carWire, afterCar) := toWire names car
      let (cdrWire, afterCdr) := toWire afterCar cdr
      (.nested [.integer 2, carWire, cdrWire], afterCdr)

def toWireAll (terms : List Term) : List Element :=
  (terms.foldl (fun (wire, names) term => let (element, next) := toWire names term; (wire ++ [element], next))
    ([], [])).1

partial def termOfWire : Element → Term
  | .nested [.integer 1, .integer index] => .var index.toNat
  | .nested [.integer 2, car, cdr] => .pair (termOfWire car) (termOfWire cdr)
  | .nested [.integer 0, element] => .atom element
  | element => .atom element

partial def variablesOfWire : Element → Nat
  | .nested [.integer 1, .integer index] => index.toNat + 1
  | .nested [.integer 2, car, cdr] => max (variablesOfWire car) (variablesOfWire cdr)
  | _ => 0

def reify (variables : Nat) (state : State) (projection : List Pattern) : List Element :=
  toWireAll (projection.map fun pattern => walkDeep state.substitution (resolve (List.range variables) pattern))

/-! ## Tables and the machine -/

/-- A call variant: the relation and its packed, reified arguments. -/
abbrev Variant := Int × List UInt8

def variantLess (left right : Variant) : Bool :=
  left.1 < right.1 || (left.1 == right.1 && lexLt left.2 right.2)

structure Entry where
  id : Int
  keyCount : Nat
  wire : List Element
  stratum : Nat
  complete : Bool
  /-- Ground answers keyed by their packed argument tuple. -/
  answers : List (List UInt8 × List Term)
  deriving Inhabited

structure Machine where
  tables : List (Variant × Entry) := []
  stratum : Nat := 0
  leading : List Nat := []
  fuel : Nat
  /-- Derive variants and clauses in reverse: the order gate a parallel fixpoint must also pass. -/
  reversed : Bool := false
  deriving Inhabited

inductive AnswerStream where
  | empty
  | cons (state : State) (rest : AnswerStream)
  | suspended (force : Machine → AnswerStream × Machine)
  | failed (reason : String)

instance : Inhabited AnswerStream := ⟨.empty⟩

abbrev Kernel := StateM Machine

def delay (action : Kernel AnswerStream) : AnswerStream :=
  .suspended fun machine => Id.run (action.run machine)

def ofStates (states : List State) : AnswerStream := states.foldr .cons .empty

/-- `mplus` swaps when its first stream is immature: this is the interleaving. -/
partial def mplus : AnswerStream → AnswerStream → AnswerStream
  | .empty, second => second
  | .failed reason, _ => .failed reason
  | .cons state rest, second => .cons state (mplus rest second)
  | .suspended force, second =>
      .suspended fun machine => let (forced, after) := force machine; (mplus second forced, after)

partial def bind (stream : AnswerStream) (goal : State → Kernel AnswerStream) : Kernel AnswerStream :=
  match stream with
  | .empty => pure .empty
  | .failed reason => pure (.failed reason)
  | .cons state rest => do
      let first ← goal state
      let others ← bind rest goal
      pure (mplus first others)
  | .suspended force =>
      pure (.suspended fun machine => let (forced, after) := force machine; Id.run ((bind forced goal).run after))

/-- Pulls up to `count` answers (all of them for `none`); forcing a suspension costs one unit of fuel. -/
partial def take (count : Option Nat) (stream : AnswerStream) : Kernel (Except String (List State × AnswerStream)) := do
  match count, stream with
  | some 0, _ => pure (.ok ([], stream))
  | _, .empty => pure (.ok ([], .empty))
  | _, .failed reason => pure (.error reason)
  | _, .cons state rest =>
      match ← take (count.map (· - 1)) rest with
      | .ok (states, remainder) => pure (.ok (state :: states, remainder))
      | .error reason => pure (.error reason)
  | _, .suspended force =>
      let machine ← get
      match machine.fuel with
      | 0 => pure (.error "fuel_exhausted")
      | remaining + 1 =>
          let (forced, after) := force { machine with fuel := remaining }
          set after
          take count forced

/-- The body of a `not` or a `collect` needs complete answers, so it is a stratum of its own. -/
def inStratum (evaluation : Kernel α) : Kernel α := do
  let outer := (← get).stratum
  modify fun machine => { machine with stratum := outer + 1 }
  let result ← evaluation
  modify fun machine => { machine with stratum := outer }
  pure result

def lookup (variant : Variant) : Kernel (Option Entry) := do
  pure (((← get).tables.find? (·.1 == variant)).map (·.2))

def putEntry (variant : Variant) (entry : Entry) : Kernel Unit :=
  modify fun machine =>
    { machine with tables := (machine.tables.filter (·.1 != variant)) ++ [(variant, entry)] }

def inProgress (stratum : Nat) (entry : Entry) : Bool := !entry.complete && entry.stratum == stratum

/-- Tuple order of the packed argument tuple: pinned, whatever the derivation order. -/
def ordered (entry : Entry) : List (List Term) :=
  (entry.answers.mergeSort fun left right => !lexLt right.1 left.1).map (·.2)

def sizes (stratum : Nat) : Kernel (List (Variant × Nat)) := do
  let tables := (← get).tables.filter fun (_, entry) => inProgress stratum entry
  pure ((tables.map fun (variant, entry) => (variant, entry.answers.length)).mergeSort
    fun left right => !variantLess right.1 left.1)

/-- Adds a pass's derived answers to the tables: a pure union, so its order does not matter. -/
def absorb (tables : List (Variant × Entry)) (derived : List (Variant × List (List UInt8 × List Term))) :
    List (Variant × Entry) :=
  tables.map fun (variant, entry) =>
    let found := (derived.filter (·.1 == variant)).flatMap (·.2)
    let added := found.foldl (init := ([] : List (List UInt8 × List Term))) fun kept answer =>
      if entry.answers.any (·.1 == answer.1) || kept.any (·.1 == answer.1) then kept else kept ++ [answer]
    (variant, { entry with answers := entry.answers ++ added })

def groundPrefix : List Term → List Element
  | .atom element :: rest => element :: groundPrefix rest
  | _ => []

def clauseGoal (arguments : List Term) : Row → Option Goal
  | (_, [.integer (.ofNat variables), .nested head, body]) =>
      match parseTerms variables head, parseGoal (fun _ => true) variables body with
      | .ok headTerms, .ok bodyGoal => some (.clause variables headTerms arguments bodyGoal)
      | _, _ => none
  | _ => none

/-- The stored rows of `id` that unify with the arguments, in key order. -/
def facts (read : RangeRead) (id : Int) (keyCount : Nat) (arguments : List Term) (state : State) : AnswerStream :=
  let keyTerms := (arguments.take keyCount).map (walk state.substitution)
  let rows := read id (groundPrefix keyTerms)
  ofStates (rows.filterMap fun (rowKeys, rowValues) =>
    if rowKeys.length == keyCount && rowValues.length + keyCount == arguments.length then
      (unifyAll state.substitution arguments ((rowKeys ++ rowValues).map .atom)).map
        fun extended => { state with substitution := extended }
    else none)

def groundAnswers (terms : List Term) (states : List State) :
    Except String (List (List UInt8 × List Term)) :=
  states.foldlM (init := []) fun found state => do
    let answer := terms.map (walkDeep state.substitution)
    unless answer.all ground do throw "instantiation"
    let packed := pack (toWireAll answer)
    pure ((found.filter (·.1 != packed)) ++ [(packed, answer)])

def compareBytes (operator : Operator) (left right : List UInt8) : Bool :=
  match operator with
  | .less => lexLt left right
  | .lessOrEqual => !lexLt right left
  | .greater => lexLt right left
  | .greaterOrEqual => !lexLt left right
  | .notEqual => left != right

mutual
  partial def solve (read : RangeRead) (goal : Goal) (levels : List Nat) (state : State) : Kernel AnswerStream :=
    match goal with
    | .unify left right =>
        match unify state.substitution (resolve levels left) (resolve levels right) with
        | some extended => pure (.cons { state with substitution := extended } .empty)
        | none => pure .empty
    | .fresh count body =>
        pure (delay (solve read body (levels ++ (List.range count).map (state.counter + ·))
          { state with counter := state.counter + count }))
    | .conj [] => pure (.cons state .empty)
    | .conj (first :: rest) => do
        let stream ← solve read first levels state
        bind stream (solve read (.conj rest) levels)
    | .disj [] => pure .empty
    | .disj [only] => solve read only levels state
    | .disj (first :: rest) => do
        let firstStream ← solve read first levels state
        let restStream ← solve read (.disj rest) levels state
        pure (mplus firstStream restStream)
    | .relation id keys values => pure (delay do
        let arguments := (keys ++ values).map fun pattern => walkDeep state.substitution (resolve levels pattern)
        if (read ruleRelation [.integer id]).isEmpty then
          pure (facts read id keys.length arguments state)
        else
          match ← tabledAnswers read id keys.length arguments with
          | .ok answers =>
              pure (ofStates (answers.filterMap fun answer =>
                (unifyAll state.substitution arguments answer).map
                  fun extended => { state with substitution := extended }))
          | .error reason => pure (.failed reason))
    | .clause variables head arguments body =>
        let clauseLevels := (List.range variables).map (state.counter + ·)
        let bound := (head.zip arguments).map fun (headTerm, argument) => Goal.unify headTerm (.term argument)
        solve read (.conj (bound ++ [body])) clauseLevels { state with counter := state.counter + variables }
    | .collect count template body list => do
        let innerLevels := levels ++ (List.range count).map (state.counter + ·)
        let result ← inStratum do
          take none (← solve read body innerLevels { state with counter := state.counter + count })
        match result with
        | .ok (answers, _) =>
            let items := answers.map fun answer => walkDeep answer.substitution (resolve innerLevels template)
            let collected := items.foldr Term.pair (.atom (.nested []))
            let nextCounter := answers.foldl (fun highest answer => max highest answer.counter) (state.counter + count)
            match unify state.substitution (resolve levels list) collected with
            | some extended => pure (.cons { substitution := extended, counter := nextCounter } .empty)
            | none => pure .empty
        | .error reason => pure (.failed reason)
    | .negation body => do
        let result ← inStratum do take (some 1) (← solve read body levels state)
        match result with
        | .ok ([], _) => pure (.cons state .empty)
        | .ok _ => pure .empty
        | .error reason => pure (.failed reason)
    | .compare operator left right =>
        match walk state.substitution (resolve levels left), walk state.substitution (resolve levels right) with
        | .atom leftElement, .atom rightElement =>
            if compareBytes operator (pack [leftElement]) (pack [rightElement]) then pure (.cons state .empty)
            else pure .empty
        | _, _ => pure (.failed "instantiation")

  /-- One pass over a relation's facts and clauses, with no table: what saturation repeats. -/
  partial def derivations (read : RangeRead) (id : Int) (keyCount : Nat) (arguments : List Term) (state : State) :
      Kernel AnswerStream := do
    let rows := read ruleRelation [.integer id]
    let clauses := (if (← get).reversed then rows.reverse else rows).filterMap (clauseGoal arguments)
    let fromFacts := facts read id keyCount arguments state
    pure (mplus fromFacts (← solve read (.disj clauses) [] state))

  partial def tabledAnswers (read : RangeRead) (id : Int) (keyCount : Nat) (arguments : List Term) :
      Kernel (Except String (List (List Term))) := do
    let wire := toWireAll arguments
    let variant := (id, pack wire)
    let stratum := (← get).stratum
    match ← lookup variant with
    | some entry =>
        if entry.complete || entry.stratum == stratum then pure (.ok (ordered entry))
        else pure (.error "unstratified")
    | none =>
        putEntry variant { id, keyCount, wire, stratum, complete := false, answers := [] }
        lead read variant stratum

  /-- The first call of a variant in a stratum saturates the stratum; later calls read the tables. -/
  partial def lead (read : RangeRead) (variant : Variant) (stratum : Nat) :
      Kernel (Except String (List (List Term))) := do
    if (← get).leading.contains stratum then return .ok []
    modify fun machine => { machine with leading := stratum :: machine.leading }
    let result ← saturate read stratum
    modify fun machine => { machine with leading := machine.leading.filter (· != stratum) }
    match result with
    | .ok () => pure (.ok (((← lookup variant).map ordered).getD []))
    | .error reason =>
        modify fun machine =>
          { machine with tables := machine.tables.filter fun (_, entry) => !inProgress stratum entry }
        pure (.error reason)

  /-- Iterates `step` to the least fixpoint of the stratum's in-progress tables, then completes them. -/
  partial def saturate (read : RangeRead) (stratum : Nat) : Kernel (Except String Unit) := do
    let before ← sizes stratum
    match ← step read (before.map (·.1)) with
    | .error reason => pure (.error reason)
    | .ok derived =>
        modify fun machine => { machine with tables := absorb machine.tables derived }
        if (← sizes stratum) == before then
          modify fun machine =>
            { machine with tables := machine.tables.map fun (variant, entry) =>
                (variant, if inProgress stratum entry then { entry with complete := true } else entry) }
          pure (.ok ())
        else saturate read stratum

  /-- One pass: every variant derives against the tables as the pass found them, since nothing is
  written until `absorb`. So the answers do not depend on the order, and the variants could run in
  parallel. -/
  partial def step (read : RangeRead) (variants : List Variant) :
      Kernel (Except String (List (Variant × List (List UInt8 × List Term)))) := do
    let ordered := if (← get).reversed then variants.reverse else variants
    ordered.foldlM (init := .ok []) fun result variant =>
      match result with
      | .ok derived => do
          match ← derive read variant with
          | .ok found => pure (.ok (derived ++ [(variant, found)]))
          | .error reason => pure (.error reason)
      | failed => pure failed

  partial def derive (read : RangeRead) (variant : Variant) :
      Kernel (Except String (List (List UInt8 × List Term))) := do
    let some entry ← lookup variant | pure (.ok [])
    let terms := entry.wire.map termOfWire
    let count := entry.wire.foldl (fun highest element => max highest (variablesOfWire element)) 0
    let stream ← derivations read entry.id entry.keyCount terms { substitution := {}, counter := count }
    match ← take none stream with
    | .error reason => pure (.error reason)
    | .ok (states, _) => pure (groundAnswers terms states)
end

/-- The answers of `goal` with `variables` fresh variables, as a stream to `take` from. -/
def run (read : RangeRead) (variables : Nat) (goal : Goal) : Kernel AnswerStream :=
  solve read goal (List.range variables) { substitution := {}, counter := variables }

end Hidama.Kanren
