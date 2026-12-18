import Hidama.WireCases
/-!
# hidama — replaying the golden exchanges against the kernel

Folds `WireCases.steps` over a list of rows, one snapshot per version. A commit's operations apply when
its written response is `committed`, with the allocated keys it names; a computed step gets the kernel's
responses over the snapshot it reads.
-/
namespace Hidama.WireReplay

open Hidama.TupleCodec Hidama.Kanren Hidama.LogicRequests Hidama.WireCases

structure StoredRow where
  space : Nat
  relation : Int
  keys : List Element
  values : List Element

abbrev Snapshot := List StoredRow

def StoredRow.key (row : StoredRow) : List UInt8 := pack (.integer row.space :: .integer row.relation :: row.keys)

def startsWith (keyPrefix key : List UInt8) : Bool := keyPrefix.isPrefixOf key

def reads (snapshot : Snapshot) (space : Nat) : RangeRead := fun relation keyPrefix =>
  let packedPrefix := pack (.integer space :: .integer relation :: keyPrefix)
  let rows := snapshot.filter fun row => startsWith packedPrefix row.key
  (rows.mergeSort fun left right => !lexLt right.key left.key).map fun row => (row.keys, row.values)

def database (reversed : Bool) (versions : List Snapshot) : Database :=
  { latest := versions.length - 1, reversed, readAt := fun readVersion => versions[readVersion]?.map reads }

def groundElement (bindings : List (Nat × Element)) : Element → Option Element
  | .nested [.integer 0, element] => some element
  | .nested [.integer 1, .integer level] => bindings.lookup level.toNat
  | _ => none

def applyOperation (space : Nat) (bindings : List (Nat × Element)) (snapshot : Snapshot) : Element → Snapshot
  | .nested [.string "assert", .integer relation, .nested keys, .nested values] =>
      match keys.mapM (groundElement bindings), values.mapM (groundElement bindings) with
      | some keyElements, some valueElements =>
          let row : StoredRow := { space, relation, keys := keyElements, values := valueElements }
          snapshot.filter (·.key != row.key) ++ [row]
      | _, _ => snapshot
  | .nested [.string "retract", .integer relation, .nested keys] =>
      match keys.mapM (groundElement bindings) with
      | some keyElements => snapshot.filter (·.key != pack (.integer space :: .integer relation :: keyElements))
      | none => snapshot
  | .nested [.string "retract_prefix", .integer relation, .nested keys] =>
      match keys.mapM (groundElement bindings) with
      | some keyElements =>
          snapshot.filter fun row => !startsWith (pack (.integer space :: .integer relation :: keyElements)) row.key
      | none => snapshot
  | _ => snapshot

/-- The levels the commit's `allocate` operations bind, in order, to the keys its response names. -/
def allocations (operations allocated : List Element) : List (Nat × Element) :=
  let levels := operations.filterMap fun
    | .nested [.string "allocate", .integer level, _] => some level.toNat
    | _ => none
  levels.zip allocated

def commitVersions (versions : List Snapshot) (request : List Element) (responses : List (List Element)) :
    List Snapshot :=
  match request, responses with
  | [.string "commit", _, .integer (.ofNat space), _, _, _, .nested operations],
      [[.string "committed", _, .nested allocated]] =>
      let latest := versions.getLastD []
      versions ++ [operations.foldl (applyOperation space (allocations operations allocated)) latest]
  | _, _ => versions

/-- The steps with every computed request turned into an exchange with the kernel's responses. -/
def replay (steps : List Step) (reversed : Bool := false) : List Step :=
  (steps.foldl (init := (([[]] : List Snapshot), ([] : List Step))) fun (versions, resolved) step =>
    match step with
    | .reset _ => ([[]], resolved ++ [step])
    | .computed name request =>
        (versions, resolved ++ [.exchange name request ((answer (database reversed versions) request).getD [])])
    | .exchange _ request responses => (commitVersions versions request responses, resolved ++ [step])
    | .raw .. => (versions, resolved ++ [step])).2

end Hidama.WireReplay
