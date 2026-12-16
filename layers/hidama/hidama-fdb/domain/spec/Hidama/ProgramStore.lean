import Hidama.RelationalStore
import Hidama.Casync
/-!
# hidama — programs as `program` rows over casync blobs (spec)

Programs are facts (`docs/design/one-engine.md`, tier 0). A `program` row names one program by an
integer id and gives its kind, its program version and the address of its content. The content is a
casync blob, chunked and indexed as desync does it (`Hidama/Casync.lean`):

- **`chunk`**: key (id), value (content). The id is the SHA-512/256 of the content. Chunks are shared
  by every index in the space.
- **`chunk_index`**: key (index, end offset), value (chunk id). One row per caibx table item, so no
  blob is capped by the size of one value, and each fact is one item.
- **Address**: the SHA-512/256 of the caibx that the index rows rebuild, with the store's fixed
  chunk sizes. The caibx commits to each chunk's id and size, so a blob whose index and chunks verify
  is the content the address names.

These are catalogued relations: their ids and layouts come from `schema` rows, so this spec fixes only
the headings a loader recognizes, by relation name. The ids in the cases are fixtures; step 3b assigns
the real ones.

- **Kind**: 1 is the resolved program. Every other kind is reserved, so a loader refuses it.
- **Program version**: a value column, separate from the row's catalog version. The loader watches
  one key per program, and a new version rewrites that key.
- **Chunk sizes**: desync's defaults allow 256 KiB, which is not one FDB value (100,000 bytes). The
  store uses 4, 16 and 48 KiB (`desync make -m 4:16:48`).
- **Plain chunks**: a chunk value is the plaintext. A later `schema` version can append a compression
  column; the desync export compresses with zstd as desync's chunk store does.
- **No empty blob**: with no index rows, an empty index cannot be told from an absent one.
- **Space**: a program's index and chunks are in the program row's space.

A loader refuses in this order, and the first failing check names the refusal: the row does not
decode under the catalog; it is not a row of a `program` relation; its kind is unknown; its address is
not 32 bytes; no index rows in its space have that address; an index row's chunk id is not 32 bytes
or its end offset is not positive; the rebuilt caibx does not hash to the address; a chunk is over
the maximum size; a chunk the index names is absent; a chunk's content does not hash to its id; a
chunk's length is not its index size.
-/
namespace Hidama.ProgramStore

open Hidama.TupleCodec Hidama.RelationalStore Hidama.Casync

def programLayout : Layout :=
  { name := "program", keyColumns := [⟨"program", .integer⟩],
    valueColumns := [⟨"kind", .integer⟩, ⟨"version", .integer⟩, ⟨"index", .bytes⟩] }

def chunkLayout : Layout :=
  { name := "chunk", keyColumns := [⟨"id", .bytes⟩], valueColumns := [⟨"content", .bytes⟩] }

def chunkIndexLayout : Layout :=
  { name := "chunk_index", keyColumns := [⟨"index", .bytes⟩, ⟨"end_offset", .integer⟩],
    valueColumns := [⟨"chunk", .bytes⟩] }

def idLength : Nat := 32

/-- FDB's value size limit (Known Limitations in FDB's documentation). -/
def fdbValueLimit : Nat := 100000

def chunkMinimum : Nat := 4096
def chunkAverage : Nat := 16384

/-- 48 KiB. The tuple layer writes each 0x00 of a byte string as two bytes, so a chunk packs to at
    most 2 × 49,152 + 12 bytes with its catalog version: 98,316, under `fdbValueLimit`. -/
def chunkMaximum : Nat := 49152

def chunkContents (content : List UInt8) : List (List UInt8) :=
  chunkSpansAvg content chunkMinimum chunkAverage chunkMaximum

def caibxOf (table : List (ChunkId × Nat)) : List UInt8 := caibxWrite table chunkMinimum chunkAverage chunkMaximum

def tableOf (content : List UInt8) : List (ChunkId × Nat) :=
  (chunkContents content).map fun chunk => (sha512_256 chunk, chunk.length)

def addressOf (content : List UInt8) : List UInt8 := sha512_256 (caibxOf (tableOf content))

inductive ProgramKind where
  | resolved
  deriving DecidableEq, Repr

def ProgramKind.number : ProgramKind → Int
  | .resolved => 1

def ProgramKind.ofNumber : Int → Option ProgramKind
  | .ofNat 1 => some .resolved
  | _ => none

/-- Later versions of a heading may append value columns, as `schema`'s own versions do. -/
def extendsHeading (layout heading : Layout) : Bool :=
  layout.name == heading.name && layout.keyColumns == heading.keyColumns &&
    heading.valueColumns.isPrefixOf layout.valueColumns

def layoutOf (catalog : Catalog) (row : Row) : Option Layout :=
  catalog.lookup row.space row.relation row.version

def hasHeading (catalog : Catalog) (heading : Layout) (row : Row) : Bool :=
  (layoutOf catalog row).any (extendsHeading · heading)

inductive Refusal where
  | undecodable
  | notProgram
  | unknownKind
  | addressLength
  | indexAbsent
  | indexMalformed
  | addressMismatch
  | chunkOversize
  | chunkAbsent
  | chunkMismatch
  | chunkLength
  deriving DecidableEq, Repr

def Refusal.text : Refusal → String
  | .undecodable => "undecodable"
  | .notProgram => "not-program"
  | .unknownKind => "unknown-kind"
  | .addressLength => "address-length"
  | .indexAbsent => "index-absent"
  | .indexMalformed => "index-malformed"
  | .addressMismatch => "address-mismatch"
  | .chunkOversize => "chunk-oversize"
  | .chunkAbsent => "chunk-absent"
  | .chunkMismatch => "chunk-mismatch"
  | .chunkLength => "chunk-length"

structure Program where
  space : Nat
  program : Int
  kind : ProgramKind
  version : Int
  address : List UInt8
  content : List UInt8

/-- Rows that a store holds. A write replaces the row with the same key, as an FDB set does. -/
abbrev Rows := List Row

def sameKey (row other : Row) : Bool :=
  row.space == other.space && row.relation == other.relation && row.key == other.key

def writeRow (rows : Rows) (row : Row) : Rows := row :: rows.filter (!sameKey · row)

def clearKey (rows : Rows) (key : Key) : Rows := rows.filter (·.keyBytes != key)

/-- The index's table items in key order, which is end-offset order: (end offset, chunk id). -/
def indexItems (catalog : Catalog) (rows : Rows) (space : Nat) (address : List UInt8) :
    List (Int × List UInt8) :=
  let items := rows.filterMap fun row =>
    match row.key, row.value with
    | [.bytes index, .integer endOffset], .bytes chunk :: _ =>
        if row.space == space && index == address && hasHeading catalog chunkIndexLayout row then
          some (endOffset, chunk)
        else none
    | _, _ => none
  items.mergeSort fun first second => first.1 ≤ second.1

/-- (chunk id, size) from end offsets. Rows keyed by end offset cannot repeat or reorder one. -/
def tableOfItems : Int → List (Int × List UInt8) → List (ChunkId × Nat)
  | _, [] => []
  | previous, (endOffset, chunk) :: rest => (chunk, (endOffset - previous).toNat) :: tableOfItems endOffset rest

def findChunk (catalog : Catalog) (rows : Rows) (space : Nat) (id : List UInt8) : Option (List UInt8) :=
  match rows.find? (fun row => row.space == space && row.key == [.bytes id] && hasHeading catalog chunkLayout row) with
  | some { value := .bytes content :: _, .. } => some content
  | _ => none

def gatherChunks (catalog : Catalog) (rows : Rows) (space : Nat) :
    List (ChunkId × Nat) → Except Refusal (List (List UInt8))
  | [] => .ok []
  | (id, size) :: rest =>
      match findChunk catalog rows space id with
      | none => .error .chunkAbsent
      | some content =>
          if sha512_256 content != id then .error .chunkMismatch
          else if content.length != size then .error .chunkLength
          else (gatherChunks catalog rows space rest).map (content :: ·)

def assembleBlob (catalog : Catalog) (rows : Rows) (space : Nat) (address : List UInt8) :
    Except Refusal (List UInt8) :=
  let items := indexItems catalog rows space address
  if items.isEmpty then .error .indexAbsent
  else if items.any (fun item => item.1 ≤ 0 || item.2.length != idLength) then .error .indexMalformed
  else
    let table := tableOfItems 0 items
    if sha512_256 (caibxOf table) != address then .error .addressMismatch
    else if table.any (fun item => chunkMaximum < item.2) then .error .chunkOversize
    else (gatherChunks catalog rows space table).map List.flatten

def loadRow (catalog : Catalog) (rows : Rows) (row : Row) : Except Refusal Program :=
  match hasHeading catalog programLayout row, row.key, row.value with
  | true, [.integer program], .integer kindNumber :: .integer version :: .bytes address :: _ =>
      match ProgramKind.ofNumber kindNumber with
      | none => .error .unknownKind
      | some kind =>
          if address.length ≠ idLength then .error .addressLength
          else match assembleBlob catalog rows row.space address with
            | .ok content => .ok { space := row.space, program, kind, version, address, content }
            | .error reason => .error reason
  | _, _, _ => .error .notProgram

def loadProgram (catalog : Catalog) (rows : Rows) (key : Key) (value : Val) : Except Refusal Program :=
  match decodeRow catalog key value with
  | some row => loadRow catalog rows row
  | none => .error .undecodable

/-! ## Proofs -/

theorem gatherChunks_ok {catalog : Catalog} {rows : Rows} {space : Nat} :
    ∀ {table : List (ChunkId × Nat)} {parts : List (List UInt8)},
      gatherChunks catalog rows space table = .ok parts →
      parts.map sha512_256 = table.map (·.1) ∧ parts.map List.length = table.map (·.2)
  | [], parts, h => by
      simp only [gatherChunks, Except.ok.injEq] at h; subst h; simp
  | (id, size) :: rest, parts, h => by
      unfold gatherChunks at h
      split at h
      · simp at h
      · rename_i content hfound
        split at h
        · simp at h
        · rename_i hid
          split at h
          · simp at h
          · rename_i hsize
            cases hrest : gatherChunks catalog rows space rest with
            | error reason => simp [hrest, Except.map] at h
            | ok tail =>
                simp only [hrest, Except.map, Except.ok.injEq] at h
                subst h
                obtain ⟨hids, hsizes⟩ := gatherChunks_ok hrest
                simp_all

/-- A loaded program's content is its index's chunks in end-offset order; each chunk hashes to the
    id the index names and has the size it gives, and the index hashes to the address. -/
theorem loadRow_ok {catalog : Catalog} {rows : Rows} {row : Row} {program : Program}
    (h : loadRow catalog rows row = .ok program) :
    program.kind = .resolved ∧ program.address.length = idLength ∧ program.space = row.space ∧
      sha512_256 (caibxOf (tableOfItems 0 (indexItems catalog rows row.space program.address))) =
        program.address ∧
      ∃ parts : List (List UInt8), parts.map sha512_256 =
          (tableOfItems 0 (indexItems catalog rows row.space program.address)).map (·.1) ∧
        parts.map List.length =
          (tableOfItems 0 (indexItems catalog rows row.space program.address)).map (·.2) ∧
        program.content = parts.flatten := by
  unfold loadRow at h
  split at h
  · split at h
    · simp at h
    · rename_i kind hkind
      split at h
      · simp at h
      · rename_i hlength
        split at h
        · rename_i content hcontent
          simp only [Except.ok.injEq] at h
          subst h
          unfold assembleBlob at hcontent
          simp only at hcontent
          split at hcontent
          · simp at hcontent
          · split at hcontent
            · simp at hcontent
            · split at hcontent
              · simp at hcontent
              · rename_i haddress
                split at hcontent
                · simp at hcontent
                · simp only [Except.map] at hcontent
                  split at hcontent
                  · simp at hcontent
                  · rename_i parts hgather
                    simp only [Except.ok.injEq] at hcontent
                    obtain ⟨hids, hsizes⟩ := gatherChunks_ok hgather
                    refine ⟨?_, by simpa using hlength, rfl, by simpa using haddress, parts, hids, hsizes,
                      hcontent.symm⟩
                    cases kind; rfl
        · simp at h
  · simp at h

end Hidama.ProgramStore
