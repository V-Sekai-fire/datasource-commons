import Hidama.StoreCases
import Hidama.RelationalStore
/-!
# hidama — the row and catalog cases of the relational store v1 format

One replay of `schema` rows and data rows for the gate (`lake exe store-vectors`), which checks each
step's expected outcome, and for the rows corpus (`lake exe store-corpus`), which carries the spec's
answers to every catalog loader.

The replay fixes the order of the steps. The spec defines how one `schema` row joins a catalog
(`decodeRow`, then `Entry.ofRow`, then `Catalog.add`), not the order in which a loader reads them: in
key order a pinned relation's rows sort before `schema`'s own versions, so a version of `schema` must
already be loaded before rows written under it are.
-/
namespace Hidama.StoreRowCases

open Hidama.TupleCodec Hidama.RelationalStore

def hexDigit (character : Char) : Nat :=
  if character.isDigit then character.toNat - '0'.toNat else character.toLower.toNat - 'a'.toNat + 10

def bytesOfHex (text : String) : List UInt8 :=
  ((text.splitOn " ").filter (· ≠ "")).map fun token =>
    UInt8.ofNat (token.foldl (fun value character => value * 16 + hexDigit character) 0)

def greeting (valueColumns : List Column) : Layout :=
  { name := "greeting", keyColumns := [⟨"id", .bytes⟩], valueColumns }

def greetingVersion0 : Entry :=
  { space := 7, relation := 1, version := 0, layout := greeting [⟨"count", .integer⟩] }

def greetingVersion1 : Entry :=
  { space := 7, relation := 1, version := 1,
    layout := greeting [⟨"count", .integer⟩, ⟨"label", .string⟩] }

def pinnedExample : Entry :=
  { space := 0, relation := -1, version := 0,
    layout := { name := "pinned_example", keyColumns := [⟨"island", .integer⟩],
                valueColumns := [⟨"epoch", .integer⟩] } }

def greetingRow0 : Row :=
  { space := 7, relation := 1, version := 0, key := [.bytes [0x00, 0x01]], value := [.integer 42] }

def greetingRow1 : Row := { greetingRow0 with version := 1, value := [.integer 42, .string "hi"] }

def keyChange : Entry :=
  { greetingVersion1 with
    version := 2, layout := { greetingVersion1.layout with keyColumns := [⟨"id", .integer⟩] } }

/-- A version of `schema` that appends a value column, so its rows carry a comment. -/
def schemaVersion1 : Entry :=
  { metaSchemaEntry with version := 1, layout := { metaSchema with
    valueColumns := metaSchema.valueColumns ++ [⟨"comment", .string⟩] } }

def note : Layout := { name := "note", keyColumns := [⟨"id", .integer⟩], valueColumns := [⟨"text", .string⟩] }

/-- The `schema` row of relation 2, written under `schema` version 1. -/
def noteSchemaRow : Row :=
  { space := 7, relation := schemaRelation, version := 1, key := [.integer 2, .integer 0],
    value := note.values ++ [.string "added by a schema row alone"] }

def noteRow : Row := { space := 7, relation := 2, version := 0, key := [.integer 5], value := [.string "hello"] }

def widest : Int := 2 ^ 64 - 1

def wideEntry : Entry := { greetingVersion0 with relation := widest }

def wideRow : Row := { greetingRow0 with relation := widest }

def widePinnedEntry : Entry := { pinnedExample with relation := -widest }

def widePinnedRow : Row :=
  { space := 7, relation := -widest, version := 0, key := [.integer 3], value := [.integer 5] }

def pinnedRow : Row := { widePinnedRow with relation := -1 }

def schemaRow (space : Nat) (key value : List Element) : Row :=
  { space, relation := schemaRelation, version := 0, key, value }

inductive Step where
  /-- The catalog goes back to the root alone. -/
  | reset (name : String)
  /-- A `schema` row joins the catalog (`added`), or the catalog stays as it was. -/
  | schema (name : String) (key value : List UInt8) (added : Bool)
  /-- A row decodes under the catalog so far (`decodes`), or is rejected. -/
  | row (name : String) (key value : List UInt8) (decodes : Bool)

def schemaStep (name : String) (row : Row) (added : Bool) : Step :=
  .schema name row.keyBytes row.valueBytes added

def rowStep (name : String) (row : Row) (decodes : Bool) : Step := .row name row.keyBytes row.valueBytes decodes

def steps : List Step := [
  .reset "greeting",
  rowStep "planted: a row before its relation's schema row is rejected" greetingRow0 false,
  schemaStep "greeting version 0" greetingVersion0.row true,
  rowStep "a relation added by a schema row alone" greetingRow0 true,
  rowStep "a row of a version not yet catalogued is rejected" greetingRow1 false,
  schemaStep "greeting version 1" greetingVersion1.row true,
  rowStep "old row decodes after a catalog change" greetingRow0 true,
  rowStep "new row decodes" greetingRow1 true,
  .row "a version-1 row in version-0 shape is rejected" greetingRow0.keyBytes (bytesOfHex "15 01 15 2A") false,
  .row "planted: raw bytes typed 0x02 in a bytes column are rejected" (bytesOfHex "15 07 15 01 02 61 62 00")
    greetingRow0.valueBytes false,
  rowStep "a space relation is not catalogued in another space" { greetingRow0 with space := 8 } false,
  .row "a negative space is rejected" (pack [.integer (-1), .integer 1, .bytes [0x00, 0x01]])
    greetingRow0.valueBytes false,
  .row "a negative version is rejected" greetingRow0.keyBytes (pack [.integer (-1), .integer 42]) false,
  schemaStep "a reused version is refused" greetingVersion1.row false,
  schemaStep "a new version that changes the key columns is refused" keyChange.row false,
  schemaStep "the root's own row is refused" metaSchemaEntry.row false,
  schemaStep "a pinned layout outside space 0 is refused" { pinnedExample with space := 7 }.row false,
  schemaStep "a pinned layout in space 0" pinnedExample.row true,
  rowStep "a pinned row in a space decodes with space 0's layout" pinnedRow true,
  schemaStep "a schema row with one key column is refused" (schemaRow 7 [.integer 3] greetingVersion0.layout.values)
    false,
  schemaStep "a schema row of a negative version is refused"
    (schemaRow 7 [.integer 3, .integer (-1)] greetingVersion0.layout.values) false,
  schemaStep "a column of an unknown family code is refused"
    (schemaRow 7 [.integer 3, .integer 0]
      [.string "odd", .nested [.nested [.string "id", .integer 99]], .nested []]) false,
  schemaStep "a trailing column under schema version 0 is refused"
    (schemaRow 7 [.integer 3, .integer 0] (greetingVersion0.layout.values ++ [.string "extra"])) false,
  schemaStep "a widest space relation id" wideEntry.row true,
  rowStep "a row of the widest space relation id decodes" wideRow true,
  schemaStep "a widest pinned relation id" widePinnedEntry.row true,
  rowStep "a row of the widest pinned relation id decodes" widePinnedRow true,
  .reset "schema versions",
  schemaStep "a schema row written under a schema version not yet loaded is refused" noteSchemaRow false,
  schemaStep "a version of schema outside space 0 is refused" { schemaVersion1 with space := 7 }.row false,
  schemaStep "a version of schema that drops a root column is refused"
    { schemaVersion1 with layout := { metaSchema with valueColumns := metaSchema.valueColumns.take 2 } }.row false,
  schemaStep "a version of schema that appends a value column" schemaVersion1.row true,
  schemaStep "a schema row written under schema version 1" noteSchemaRow true,
  rowStep "a row of the relation that schema version 1 added decodes" noteRow true ]

inductive Outcome where
  | reset
  | added
  | refused
  | decoded (row : Row)
  | rejected

def addSchemaRow (catalog : Catalog) (key value : List UInt8) : Option Catalog :=
  ((decodeRow catalog key value).bind Entry.ofRow).bind (Catalog.add catalog)

def replay (catalog : Catalog) : List Step → List Outcome
  | [] => []
  | .reset _ :: rest => .reset :: replay [] rest
  | .schema _ key value _ :: rest =>
      match addSchemaRow catalog key value with
      | some next => .added :: replay next rest
      | none => .refused :: replay catalog rest
  | .row _ key value _ :: rest =>
      match decodeRow catalog key value with
      | some row => .decoded row :: replay catalog rest
      | none => .rejected :: replay catalog rest

def Step.holds : Step → Outcome → Bool
  | .reset _, .reset => true
  | .schema _ _ _ true, .added => true
  | .schema _ _ _ false, .refused => true
  | .row _ _ _ true, .decoded _ => true
  | .row _ _ _ false, .rejected => true
  | _, _ => false

def Step.name : Step → String
  | .reset name | .schema name _ _ _ | .row name _ _ _ => name

end Hidama.StoreRowCases
