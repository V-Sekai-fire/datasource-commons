import Hidama.Tuple
/-!
# hidama — the relational store v1: rows, catalog and meta-schema (spec)

A row is one FDB key and value, both tuples of `Hidama/Tuple.lean`: key `(space, relation, key
columns…)`, value `(version, value columns…)`. The format fixes only this shape, the codec, and one
hardcoded layout, `metaSchema`: relation 0 (`schema`) at version 0. Every other layout is a `schema`
row, so a new or changed relation is a data commit.

- **Space**: a u64; space 0 holds the platform's own relations.
- **Relation**: an integer, so a rename rewrites one `schema` row; a string id would put the name in
  every key. 0 is `schema`. A positive id belongs to its space, with its `schema` row there. A
  negative id is pinned by the platform, the same in every space (what netphysd's native code reads
  until step 9), with its `schema` row in space 0. The sign split caps neither side.
- **Version**: per relation, so a change to one relation leaves every other's rows as they are. A
  value carries the version that wrote it, so old rows decode and re-encode on their next write.
- **Key columns** never change across a relation's versions, because the key carries no version.

An absent attribute is a missing satellite row, never a null or a sentinel. A released lease: the
lease row holds the island's epoch and is always present, because the next claim must bump past it.
The holder (owner, expiry) is a satellite row that exists only while the lease is held; release
deletes it in the transaction that bumps the epoch. Claim, transfer and release all write the lease
row, so it stays the one key on which two authority decisions conflict. The slice's owner 0 and
expiry 0 are sentinels that step 3b replaces; step 3b also assigns the ids and headings.
-/
namespace Hidama.RelationalStore

open Hidama.TupleCodec
open Hidama.Storage (keyLe keyLt)

structure Column where
  name : String
  family : TypeFamily
  deriving DecidableEq, Repr

structure Layout where
  name : String
  keyColumns : List Column
  valueColumns : List Column
  deriving DecidableEq, Repr

def schemaRelation : Int := 0

/-- Later versions of `schema` only append value columns, so every version's rows start with these
    three. -/
def metaSchema : Layout :=
  { name := "schema",
    keyColumns := [⟨"relation", .integer⟩, ⟨"version", .integer⟩],
    valueColumns := [⟨"name", .string⟩, ⟨"key_columns", .nested⟩, ⟨"value_columns", .nested⟩] }

def allFamilies : List TypeFamily := [.bytes, .string, .nested, .integer, .double, .boolean]

def familyOfNumber (code : Int) : Option TypeFamily :=
  allFamilies.find? fun family => (family.code : Int) == code

def Column.element (column : Column) : Element :=
  .nested [.string column.name, .integer column.family.code]

def Column.ofElement : Element → Option Column
  | .nested [.string name, .integer code] => (familyOfNumber code).map fun family => { name, family }
  | _ => none

def Layout.values (layout : Layout) : List Element :=
  [.string layout.name, .nested (layout.keyColumns.map Column.element),
    .nested (layout.valueColumns.map Column.element)]

/-- Reads the three columns every version of `schema` starts with. -/
def Layout.ofValues : List Element → Option Layout
  | .string name :: .nested keys :: .nested values :: _ =>
      match keys.mapM Column.ofElement, values.mapM Column.ofElement with
      | some keyColumns, some valueColumns => some { name, keyColumns, valueColumns }
      | _, _ => none
  | _ => none

structure Row where
  space : Nat
  relation : Int
  version : Nat
  key : List Element
  value : List Element

def Row.valid (row : Row) : Prop :=
  row.space < 2 ^ 64 ∧ row.relation.natAbs < 2 ^ 64 ∧ row.version < 2 ^ 64 ∧
    validElements row.key = true ∧ validElements row.value = true

def Row.keyBytes (row : Row) : Key := pack (.integer row.space :: .integer row.relation :: row.key)

def Row.valueBytes (row : Row) : Val := pack (.integer row.version :: row.value)

def conforms : List Column → List Element → Bool
  | [], [] => true
  | column :: columns, element :: elements => column.family == element.family && conforms columns elements
  | _, _ => false

structure Entry where
  space : Nat
  relation : Int
  version : Nat
  layout : Layout

abbrev Catalog := List Entry

def catalogSpace (space : Nat) (relation : Int) : Nat := if relation ≤ 0 then 0 else space

def Catalog.find (catalog : Catalog) (space : Nat) (relation : Int) (version : Nat) : Option Layout :=
  (catalog.find? fun entry =>
    entry.space == space && entry.relation == relation && entry.version == version).map (·.layout)

def Catalog.lookup (catalog : Catalog) (space : Nat) (relation : Int) (version : Nat) :
    Option Layout :=
  if relation = schemaRelation ∧ version = 0 then some metaSchema
  else catalog.find (catalogSpace space relation) relation version

def decodeRow (catalog : Catalog) (key : Key) (value : Val) : Option Row :=
  match unpack key, unpack value with
  | some (.integer space :: .integer relation :: keyColumns), some (.integer version :: valueColumns) =>
      if 0 ≤ space ∧ 0 ≤ version then
        match catalog.lookup space.toNat relation version.toNat with
        | some layout =>
            if conforms layout.keyColumns keyColumns && conforms layout.valueColumns valueColumns then
              some { space := space.toNat, relation, version := version.toNat,
                     key := keyColumns, value := valueColumns }
            else none
        | none => none
      else none
  | _, _ => none

def Catalog.valid (catalog : Catalog) : Prop :=
  ∀ space relation version other layout otherLayout,
    catalog.lookup space relation version = some layout →
    catalog.lookup space relation other = some otherLayout →
    layout.keyColumns = otherLayout.keyColumns

def Catalog.add (catalog : Catalog) (entry : Entry) : Option Catalog :=
  if entry.space = catalogSpace entry.space entry.relation ∧
      (catalog.lookup entry.space entry.relation entry.version).isNone ∧
      (entry.relation = schemaRelation → entry.layout.keyColumns = metaSchema.keyColumns ∧
        metaSchema.valueColumns <+: entry.layout.valueColumns) ∧
      catalog.all (fun other => !(other.space == entry.space && other.relation == entry.relation) ||
        other.layout.keyColumns == entry.layout.keyColumns)
  then some (catalog ++ [entry]) else none

def Entry.row (entry : Entry) : Row :=
  { space := entry.space, relation := schemaRelation, version := 0,
    key := [.integer entry.relation, .integer entry.version], value := entry.layout.values }

def Entry.ofRow (row : Row) : Option Entry :=
  match row.relation == schemaRelation, row.key with
  | true, [.integer relation, .integer version] =>
      if 0 ≤ version then
        (Layout.ofValues row.value).map fun layout =>
          { space := row.space, relation, version := version.toNat, layout }
      else none
  | _, _ => none

def metaSchemaEntry : Entry :=
  { space := 0, relation := schemaRelation, version := 0, layout := metaSchema }

/-! ## Proofs -/

theorem familyOfNumber_code (family : TypeFamily) : familyOfNumber family.code = some family := by
  cases family <;> rfl

theorem Column.ofElement_element (column : Column) :
    Column.ofElement column.element = some column := by
  simp [Column.element, Column.ofElement, familyOfNumber_code]

theorem mapM_ofElement (columns : List Column) :
    (columns.map Column.element).mapM Column.ofElement = some columns := by
  induction columns with
  | nil => rfl
  | cons column columns ih => simp [List.mapM_cons, Column.ofElement_element, ih]

theorem Layout.ofValues_values (layout : Layout) : Layout.ofValues layout.values = some layout := by
  simp only [Layout.values, Layout.ofValues, mapM_ofElement]

theorem valid_row_key {row : Row} (hrow : row.valid) :
    validElements (.integer row.space :: .integer row.relation :: row.key) = true := by
  obtain ⟨hspace, hrelation, -, hkey, -⟩ := hrow
  simp [validElements, Element.valid, hkey, hrelation]
  omega

theorem valid_row_value {row : Row} (hrow : row.valid) :
    validElements (.integer row.version :: row.value) = true := by
  obtain ⟨-, -, hversion, -, hvalue⟩ := hrow
  simp [validElements, Element.valid, hvalue]
  omega

theorem decodeRow_row {catalog : Catalog} {row : Row} {layout : Layout} (hrow : row.valid)
    (hlayout : catalog.lookup row.space row.relation row.version = some layout)
    (hkey : conforms layout.keyColumns row.key = true)
    (hvalue : conforms layout.valueColumns row.value = true) :
    decodeRow catalog row.keyBytes row.valueBytes = some row := by
  unfold decodeRow Row.keyBytes Row.valueBytes
  rw [unpack_pack _ (valid_row_key hrow), unpack_pack _ (valid_row_value hrow)]
  simp [hlayout, hkey, hvalue]

theorem decodeRow_some {catalog : Catalog} {key : Key} {value : Val} {row : Row}
    (h : decodeRow catalog key value = some row) :
    key = row.keyBytes ∧ value = row.valueBytes ∧ row.valid ∧
      ∃ layout, catalog.lookup row.space row.relation row.version = some layout ∧
        conforms layout.keyColumns row.key = true ∧
        conforms layout.valueColumns row.value = true := by
  unfold decodeRow at h
  split at h
  · rename_i space relation keyColumns version valueColumns hkey hvalue
    obtain ⟨hkeyBytes, hkeyValid⟩ := pack_unpack hkey
    obtain ⟨hvalueBytes, hvalueValid⟩ := pack_unpack hvalue
    split at h
    · rename_i hsigns
      split at h
      · rename_i layout hlayout
        split at h
        · rename_i hconforms
          simp only [Option.some.injEq] at h
          subst h
          simp only [Bool.and_eq_true] at hconforms
          have hk : space.natAbs < 2 ^ 64 ∧ relation.natAbs < 2 ^ 64 ∧
              validElements keyColumns = true := by
            simpa [validElements, Element.valid] using hkeyValid
          have hv : version.natAbs < 2 ^ 64 ∧ validElements valueColumns = true := by
            simpa [validElements, Element.valid] using hvalueValid
          refine ⟨?_, ?_, ?_, layout, hlayout, hconforms.1, hconforms.2⟩
          · rw [← hkeyBytes, Row.keyBytes, Int.toNat_of_nonneg hsigns.1]
          · rw [← hvalueBytes, Row.valueBytes, Int.toNat_of_nonneg hsigns.2]
          · exact ⟨show space.toNat < 2 ^ 64 by omega, hk.2.1,
              show version.toNat < 2 ^ 64 by omega, hk.2.2, hv.2⟩
        · simp at h
      · simp at h
    · simp at h
  · simp at h

theorem relation_range {space : Nat} {relation : Int} {row : Row} (hrow : row.valid)
    (hspace : space < 2 ^ 64) (hrelation : relation.natAbs < 2 ^ 64) :
    (keyLe (pack [.integer space, .integer relation]) row.keyBytes = true ∧
        keyLt row.keyBytes (pack [.integer space, .integer relation] ++ [0xFF]) = true) ↔
      row.space = space ∧ row.relation = relation := by
  have hprefix : validElements [.integer space, .integer relation] = true := by
    simp [validElements, Element.valid, hrelation]; omega
  rw [Row.keyBytes, subspace_range hprefix (valid_row_key hrow)]
  constructor
  · rintro ⟨tail, htail⟩
    simp only [List.cons_append, List.nil_append, List.cons.injEq, Element.integer.injEq] at htail
    exact ⟨by omega, htail.2.1.symm⟩
  · rintro ⟨rfl, rfl⟩
    exact ⟨row.key, rfl⟩

theorem space_range {space : Nat} {row : Row} (hrow : row.valid) (hspace : space < 2 ^ 64) :
    (keyLe (pack [.integer space]) row.keyBytes = true ∧
        keyLt row.keyBytes (pack [.integer space] ++ [0xFF]) = true) ↔ row.space = space := by
  have hprefix : validElements [.integer space] = true := by
    simp [validElements, Element.valid]; omega
  rw [Row.keyBytes, subspace_range hprefix (valid_row_key hrow)]
  constructor
  · rintro ⟨tail, htail⟩
    simp only [List.cons_append, List.nil_append, List.cons.injEq, Element.integer.injEq] at htail
    omega
  · intro h
    exact ⟨.integer row.relation :: row.key, by rw [h]; rfl⟩

theorem Catalog.lookup_append {catalog : Catalog} {entry : Entry} {space : Nat} {relation : Int}
    {version : Nat} {layout : Layout} (h : catalog.lookup space relation version = some layout) :
    (catalog ++ [entry]).lookup space relation version = some layout := by
  unfold Catalog.lookup at *
  split at h
  · rw [ite_eq_left (by assumption)]; exact h
  · rename_i hnot
    rw [ite_eq_right hnot]
    unfold Catalog.find at *
    rw [List.find?_append]
    obtain ⟨found, hfound, rfl⟩ := Option.map_eq_some_iff.mp h
    simp [hfound]

theorem Catalog.lookup_append_none {catalog : Catalog} {entry : Entry} {space : Nat}
    {relation : Int} {version : Nat} {layout : Layout}
    (hnone : catalog.lookup space relation version = none)
    (h : (catalog ++ [entry]).lookup space relation version = some layout) :
    entry.space = catalogSpace space relation ∧ entry.relation = relation ∧
      entry.version = version ∧ entry.layout = layout := by
  unfold Catalog.lookup at *
  split at h
  · simp_all
  · rename_i hnot
    rw [ite_eq_right hnot] at hnone
    unfold Catalog.find at *
    rw [List.find?_append] at h
    simp only [Option.map_eq_none_iff] at hnone
    simp only [hnone, Option.none_or, List.find?_cons, List.find?_nil] at h
    split at h
    · rename_i hmatch
      simp only [Bool.and_eq_true, beq_iff_eq] at hmatch
      simp only [Option.map_some, Option.some.injEq] at h
      exact ⟨hmatch.1.1, hmatch.1.2, hmatch.2, h⟩
    · simp at h

theorem Catalog.add_eq {catalog catalog' : Catalog} {entry : Entry}
    (hadd : catalog.add entry = some catalog') :
    catalog' = catalog ++ [entry] ∧ entry.space = catalogSpace entry.space entry.relation ∧
      catalog.lookup entry.space entry.relation entry.version = none ∧
      (entry.relation = schemaRelation → entry.layout.keyColumns = metaSchema.keyColumns ∧
        metaSchema.valueColumns <+: entry.layout.valueColumns) ∧
      ∀ other ∈ catalog, other.space = entry.space → other.relation = entry.relation →
        other.layout.keyColumns = entry.layout.keyColumns := by
  unfold Catalog.add at hadd
  split at hadd
  · rename_i hcheck
    obtain ⟨hspace, hnone, hschema, hall⟩ := hcheck
    simp only [Option.some.injEq] at hadd
    refine ⟨hadd.symm, hspace, by simpa using hnone, hschema, ?_⟩
    intro other hother hs hr
    have := List.all_eq_true.mp hall other hother
    simp only [hs, hr, beq_self_eq_true, Bool.and_self, Bool.not_true, Bool.false_or,
      beq_iff_eq] at this
    exact this
  · simp at hadd

theorem Catalog.lookup_add {catalog catalog' : Catalog} {entry : Entry}
    (hadd : catalog.add entry = some catalog') {space : Nat} {relation : Int} {version : Nat}
    {layout : Layout} (h : catalog.lookup space relation version = some layout) :
    catalog'.lookup space relation version = some layout := by
  rw [(Catalog.add_eq hadd).1]
  exact Catalog.lookup_append h

theorem Catalog.mem_of_lookup {catalog : Catalog} {space : Nat} {relation : Int} {version : Nat}
    {layout : Layout} (h : catalog.lookup space relation version = some layout)
    (hroot : ¬ (relation = schemaRelation ∧ version = 0)) :
    ∃ entry ∈ catalog, entry.space = catalogSpace space relation ∧ entry.relation = relation ∧
      entry.layout = layout := by
  unfold Catalog.lookup Catalog.find at h
  rw [ite_eq_right hroot] at h
  obtain ⟨found, hfound, rfl⟩ := Option.map_eq_some_iff.mp h
  have hmatch := List.find?_some hfound
  simp only [Bool.and_eq_true, beq_iff_eq] at hmatch
  exact ⟨found, List.mem_of_find?_eq_some hfound, hmatch.1.1, hmatch.1.2, rfl⟩

/-- The empty catalog answers only the root lookup, so it is valid. -/
theorem Catalog.valid_nil : Catalog.valid [] := by
  have root : ∀ {space relation version layout},
      Catalog.lookup [] space relation version = some layout → layout = metaSchema := by
    intro space relation version layout h
    unfold Catalog.lookup Catalog.find at h
    split at h
    · exact (Option.some.inj h).symm
    · simp at h
  intro space relation version otherVersion layout otherLayout h1 h2
  rw [root h1, root h2]

theorem Catalog.add_valid {catalog catalog' : Catalog} {entry : Entry} (hvalid : catalog.valid)
    (hadd : catalog.add entry = some catalog') : catalog'.valid := by
  obtain ⟨rfl, hspace, hnone, hschema, hall⟩ := Catalog.add_eq hadd
  have hold : ∀ {space version layout}, catalog.lookup space entry.relation version = some layout →
      entry.space = catalogSpace space entry.relation →
      layout.keyColumns = entry.layout.keyColumns := by
    intro space version layout hlookup hentry
    by_cases hroot : entry.relation = schemaRelation ∧ version = 0
    · unfold Catalog.lookup at hlookup
      rw [ite_eq_left hroot] at hlookup
      simp only [Option.some.injEq] at hlookup
      subst hlookup
      exact (hschema hroot.1).1.symm
    · obtain ⟨other, hother, hs, hr, rfl⟩ := Catalog.mem_of_lookup hlookup hroot
      exact hall other hother (hs.trans hentry.symm) hr
  intro space relation version otherVersion layout otherLayout h1 h2
  cases hfirst : catalog.lookup space relation version with
  | some first =>
      rw [Catalog.lookup_append hfirst, Option.some.injEq] at h1
      subst h1
      cases hsecond : catalog.lookup space relation otherVersion with
      | some second =>
          rw [Catalog.lookup_append hsecond, Option.some.injEq] at h2
          subst h2
          exact hvalid space relation version otherVersion first second hfirst hsecond
      | none =>
          obtain ⟨hs, hr, -, rfl⟩ := Catalog.lookup_append_none hsecond h2
          subst hr
          exact hold hfirst hs
  | none =>
      obtain ⟨hs, hr, -, rfl⟩ := Catalog.lookup_append_none hfirst h1
      subst hr
      cases hsecond : catalog.lookup space entry.relation otherVersion with
      | some second =>
          rw [Catalog.lookup_append hsecond, Option.some.injEq] at h2
          subst h2
          exact (hold hsecond hs).symm
      | none =>
          obtain ⟨-, -, -, rfl⟩ := Catalog.lookup_append_none hsecond h2
          rfl

/-- Old rows still decode after a catalog change: a row's value names the version that wrote it,
    and `add` leaves every existing version as it was. -/
theorem decodeRow_add {catalog catalog' : Catalog} {entry : Entry}
    (hadd : catalog.add entry = some catalog') {key : Key} {value : Val} {row : Row}
    (h : decodeRow catalog key value = some row) : decodeRow catalog' key value = some row := by
  obtain ⟨rfl, rfl, hrow, layout, hlayout, hkey, hvalue⟩ := decodeRow_some h
  exact decodeRow_row hrow (Catalog.lookup_add hadd hlayout) hkey hvalue

theorem conforms_schema_key (relation : Int) (version : Nat) :
    conforms metaSchema.keyColumns [.integer relation, .integer version] = true := rfl

theorem conforms_schema_values (layout : Layout) :
    conforms metaSchema.valueColumns layout.values = true := rfl

theorem decodeRow_entry (catalog : Catalog) {entry : Entry} (hentry : entry.row.valid) :
    (decodeRow catalog entry.row.keyBytes entry.row.valueBytes).bind Entry.ofRow = some entry := by
  have hroot : catalog.lookup entry.row.space entry.row.relation entry.row.version
      = some metaSchema := by
    simp [Entry.row, Catalog.lookup, schemaRelation]
  rw [decodeRow_row hentry hroot (conforms_schema_key _ _) (conforms_schema_values _)]
  simp [Entry.row, Entry.ofRow, schemaRelation, Layout.ofValues_values]

/-- The bootstrap fixpoint: under the hardcoded root alone, the root's row reads back as the root. -/
theorem metaSchema_describes_itself :
    (decodeRow [] metaSchemaEntry.row.keyBytes metaSchemaEntry.row.valueBytes).bind Entry.ofRow
      = some metaSchemaEntry :=
  decodeRow_entry [] (by unfold Row.valid; decide)

end Hidama.RelationalStore
