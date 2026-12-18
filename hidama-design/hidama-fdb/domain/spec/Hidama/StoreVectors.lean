import Hidama.StoreRowCases
import Hidama.StoreProgramCases
/-!
# hidama — known vectors of the relational store v1 format (`lake exe store-vectors`)

The gate every codec of the store meets, over the cases of `Hidama/StoreCases.lean`. The known bytes
are `design/tuple.md`'s test cases and encodings that follow its rules; at ±(2^64 − 1) they are the
eight-byte forms that Java, Go and Ruby write. The corpus carries the spec's own bytes, not these.

* **Encodings** pack to their known bytes and unpack back; integers at every width boundary
  round-trip.
* **Order**: `fdbOrder` lists tuples in the order `design/tuple.md` defines, so their bytes must
  ascend.
* **Rejected**: bytes no key or value may hold. Raw bytes typed `0x02` are the planted control.
  The integer decoder, not only `unpack`, must reject the arbitrary-precision spellings of
  ±(2^64 − 1).
* **Refused**: tuples outside the store's domain, ±2^64.
* **Rows**: catalog and row bytes, decoded through the catalog. A string in a bytes column is the
  planted control.
* **Replay**: each step of `Hidama/StoreRowCases.lean` has its expected outcome. A row read before its
  relation's `schema` row is the planted control.
* **Programs**: each step of `Hidama/StoreProgramCases.lean` has its expected outcome, and a refusal
  its expected reason. The planted controls are unknown kinds, a 31-byte address, an index that does
  not hash to the address, a chunk that does not hash to its id, a missing chunk and a chunk over the
  maximum size. A caibx whose end offsets do not increase is refused, the large blob has a cut strictly
  between the minimum and maximum chunk sizes, and a chunk of `chunkMaximum` zero bytes, the worst case
  for escaping, packs under FDB's value limit.
-/

namespace Hidama.StoreVectors

open Hidama.TupleCodec Hidama.StoreCases

/-! ## Rows and the catalog -/

open Hidama.RelationalStore Hidama.StoreRowCases
open Hidama.Storage (keyLe keyLt)

def sameRow (decoded : Option Row) (expected : Row) : Bool :=
  match decoded with
  | some row => row.space == expected.space && row.relation == expected.relation &&
      row.version == expected.version && row.key == expected.key && row.value == expected.value
  | none => false

def sameEntry (decoded : Option Entry) (expected : Entry) : Bool :=
  match decoded with
  | some entry => entry.space == expected.space && entry.relation == expected.relation &&
      entry.version == expected.version && entry.layout == expected.layout
  | none => false

def rowChecks : List (String × Bool) :=
  let root := metaSchemaEntry.row
  let catalog0 := Catalog.add [] greetingVersion0
  let catalog1 := catalog0.bind (Catalog.add · greetingVersion1)
  let catalogPinned := catalog1.bind (Catalog.add · pinnedExample)
  let greetingKey := bytesOfHex "15 07 15 01 01 00 FF 01 00"
  let greetingValue0 := bytesOfHex "14 15 2A"
  let greetingValue1 := bytesOfHex "15 01 15 2A 02 68 69 00"
  let decode := fun (catalog : Option Catalog) key value => catalog.bind (decodeRow · key value)
  [ ("meta-schema row key", root.keyBytes == bytesOfHex "14 14 14 14"),
    ("meta-schema row value", root.valueBytes == bytesOfHex ("14 02 73 63 68 65 6D 61 00 05 05 02 72 " ++
      "65 6C 61 74 69 6F 6E 00 15 14 00 05 02 76 65 72 73 69 6F 6E 00 15 14 00 00 05 05 02 6E 61 6D " ++
      "65 00 15 02 00 05 02 6B 65 79 5F 63 6F 6C 75 6D 6E 73 00 15 05 00 05 02 76 61 6C 75 65 5F 63 " ++
      "6F 6C 75 6D 6E 73 00 15 05 00 00")),
    ("meta-schema row describes itself", sameEntry
      ((decodeRow [] root.keyBytes root.valueBytes).bind Entry.ofRow) metaSchemaEntry),
    ("schema row key of a space relation", greetingVersion0.row.keyBytes == bytesOfHex "15 07 14 15 01 14"),
    ("schema row value of a space relation", greetingVersion0.row.valueBytes == bytesOfHex
      ("14 02 67 72 65 65 74 69 6E 67 00 05 05 02 69 64 00 15 01 00 00 05 05 02 63 6F 75 6E 74 00 " ++
       "15 14 00 00")),
    ("schema row key of a pinned relation", pinnedExample.row.keyBytes == bytesOfHex "14 14 13 FE 14"),
    ("a schema row reads back as its entry", sameEntry
      (decode catalog0 greetingVersion0.row.keyBytes greetingVersion0.row.valueBytes |>.bind Entry.ofRow)
      greetingVersion0),
    ("catalog grows by schema rows", catalogPinned.isSome),
    ("row key", greetingRow0.keyBytes == greetingKey),
    ("row value", greetingRow0.valueBytes == greetingValue0),
    ("row decodes", sameRow (decode catalog0 greetingKey greetingValue0) greetingRow0),
    ("old row decodes after a catalog change", sameRow (decode catalog1 greetingKey greetingValue0) greetingRow0),
    ("new row decodes", sameRow (decode catalog1 greetingKey greetingValue1) greetingRow1),
    ("a row of an unknown version is rejected", (decode catalog0 greetingKey greetingValue1).isNone),
    ("planted: raw bytes typed 0x02 in a bytes column are rejected",
      (decode catalog1 (bytesOfHex "15 07 15 01 02 61 62 00") greetingValue0).isNone),
    ("control: the planted key reads under a string id column",
      (decode (Catalog.add [] { greetingVersion0 with
        layout := { greetingVersion0.layout with keyColumns := [⟨"id", .string⟩] } })
        (bytesOfHex "15 07 15 01 02 61 62 00") greetingValue0).isSome),
    ("a version-1 row in version-0 shape is rejected",
      (decode catalog1 greetingKey (bytesOfHex "15 01 15 2A")).isNone),
    ("a new version that changes the key columns is refused",
      (catalog1.bind (Catalog.add · keyChange)).isNone),
    ("a version of schema that appends a value column is accepted",
      (Catalog.add [] { metaSchemaEntry with version := 1, layout := { metaSchema with
        valueColumns := metaSchema.valueColumns ++ [⟨"comment", .string⟩] } }).isSome),
    ("a version of schema that drops a root column is refused",
      (Catalog.add [] { metaSchemaEntry with version := 1, layout := { metaSchema with
        valueColumns := metaSchema.valueColumns.take 2 } }).isNone),
    ("a reused version is refused", (catalog1.bind (Catalog.add · greetingVersion1)).isNone),
    ("a pinned layout outside space 0 is refused",
      (catalog1.bind (Catalog.add · { pinnedExample with space := 7 })).isNone),
    ("a pinned row in a space decodes with space 0's layout", sameRow
      (decode catalogPinned (bytesOfHex "15 07 13 FE 15 03") (bytesOfHex "14 15 05"))
      { space := 7, relation := -1, version := 0, key := [.integer 3], value := [.integer 5] }),
    ("a row lies in its relation's range", keyLe (pack [.integer 7, .integer 1]) greetingKey &&
      keyLt greetingKey (pack [.integer 7, .integer 1] ++ [0xFF])),
    ("a row lies outside another relation's range",
      !(keyLe (pack [.integer 7, .integer 2]) greetingKey &&
        keyLt greetingKey (pack [.integer 7, .integer 2] ++ [0xFF]))) ]

def run : IO UInt32 := do
  let mut failures := 0
  for vector in encodings do
    let packed := pack vector.tuple
    if packed != vector.bytes then
      IO.println s!"store-vectors FAIL pack {vector.name}: expected {hexOf vector.bytes}, packed {hexOf packed}"
      failures := failures + 1
    if !(unpack vector.bytes == some vector.tuple) then
      IO.println s!"store-vectors FAIL unpack {vector.name}: {hexOf vector.bytes} unpacks to {repr (unpack vector.bytes)}"
      failures := failures + 1
  for (lower, upper) in fdbOrder.zip fdbOrder.tail do
    if !lexLt (pack lower) (pack upper) then
      IO.println s!"store-vectors FAIL order: {repr lower} packs to {hexOf (pack lower)}, not below {repr upper} at {hexOf (pack upper)}"
      failures := failures + 1
  for vector in rejected do
    if let some tuple := unpack vector.bytes then
      IO.println s!"store-vectors FAIL reject {vector.name}: {hexOf vector.bytes} unpacks to {repr tuple}"
      failures := failures + 1
  -- A codec that routes 0x0B/0x1D to its integer decoder must still get no value from them.
  for vector in arbitraryPrecisionEdgeSpellings do
    match vector.bytes with
    | code :: payload =>
        if let some (value, _) := parseInteger code.toNat payload then
          IO.println s!"store-vectors FAIL integer decoder {vector.name}: {hexOf vector.bytes} parses to {value}"
          failures := failures + 1
    | [] => pure ()
  for tuple in integerWidthCases do
    if !(validElements tuple && unpack (pack tuple) == some tuple) then
      IO.println s!"store-vectors FAIL width: {repr tuple} does not round-trip"
      failures := failures + 1
  for vector in refused do
    if validElements vector.tuple then
      IO.println s!"store-vectors FAIL refuse {vector.name}: {repr vector.tuple} is in the store's domain"
      failures := failures + 1
  for (step, outcome) in steps.zip (replay [] steps) do
    if !step.holds outcome then
      IO.println s!"store-vectors FAIL replay: {step.name}"
      failures := failures + 1
  -- The worst case: every byte 0x00, escaped to two, under the widest catalog version.
  let worstChunk := pack [.integer (2 ^ 64 - 1), .bytes (List.replicate ProgramStore.chunkMaximum 0)]
  if !(worstChunk.length < ProgramStore.fdbValueLimit) then
    IO.println s!"store-vectors FAIL chunk size: a worst-case chunk packs to {worstChunk.length} bytes"
    failures := failures + 1
  let goodTable := ProgramStore.tableOf (utf8Bytes "abc")
  let repeatedOffset := ProgramStore.caibxOf (goodTable ++ [(goodTable.head!.1, 0)])
  if (Casync.caibxParse (ProgramStore.caibxOf goodTable)).isNone || (Casync.caibxParse repeatedOffset).isSome then
    IO.println "store-vectors FAIL caibx: planted end offsets that do not increase are not refused"
    failures := failures + 1
  let largeSizes := (ProgramStore.tableOf StoreProgramCases.largeContent).map (·.2)
  if !largeSizes.any (fun size => ProgramStore.chunkMinimum < size && size < ProgramStore.chunkMaximum) then
    IO.println s!"store-vectors FAIL chunker: no content-defined cut in the large blob, sizes {largeSizes}"
    failures := failures + 1
  for (step, outcome) in StoreProgramCases.steps.zip StoreProgramCases.outcomes do
    if !step.holds outcome then
      IO.println s!"store-vectors FAIL program: {step.name}"
      failures := failures + 1
  for (name, holds) in rowChecks do
    if !holds then
      IO.println s!"store-vectors FAIL row: {name}"
      failures := failures + 1
  if failures > 0 then
    IO.println s!"store-vectors: {failures} failures"
    return 1
  IO.println s!"store-vectors PASS: {encodings.length} encodings pack and unpack, {fdbOrder.length} tuples ascend in FDB order, {integerWidthCases.length} width boundaries round-trip, {rejected.length} non-store encodings rejected (planted raw bytes typed 0x02 caught), {arbitraryPrecisionEdgeSpellings.length} arbitrary-precision edge spellings rejected by the integer decoder, {refused.length} tuples outside the domain refused, {rowChecks.length} row and catalog checks hold (planted string in a bytes column caught), {steps.length} replay steps hold (planted row before its schema row rejected), {StoreProgramCases.steps.length} program steps hold (planted unknown kinds, 31-byte address, index not hashing to its address, chunk not hashing to its id, missing chunk and oversize chunk refused), planted non-increasing caibx offsets refused, the large blob cut by content, a worst-case chunk fits FDB's value limit"
  return 0

end Hidama.StoreVectors

def main : IO UInt32 := Hidama.StoreVectors.run
