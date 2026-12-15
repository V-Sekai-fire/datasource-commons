import Hidama.StoreRowCases
import Hidama.ProgramStore
/-!
# hidama — the program and blob cases of the relational store v1 format

One replay of `schema` rows, row writes, row clears and program loads for the gate (`lake exe
store-vectors`), which checks each step's expected outcome, and for the programs corpus (`lake exe
store-corpus`). The replay keeps the catalog and the rows written so far, because a program loads
only over a stored index and its chunks.

Each refusal case has one fault, and a twin without it loads. Every planted index has an address
computed over its own caibx, so only its planted fault can refuse it. The large blob is 120,000
pseudo-random bytes, so desync's chunker cuts it at content-defined boundaries and the chunk sizes
matter; `store-desync-export` hands the same blob to desync itself.
-/
namespace Hidama.StoreProgramCases

open Hidama.TupleCodec Hidama.RelationalStore Hidama.ProgramStore Hidama.Casync
open Hidama.StoreRowCases (addSchemaRow)

def entryOf (relation : Int) (layout : Layout) : Entry := { space := 0, relation, version := 0, layout }

def programRelation : Int := -2
def chunkRelation : Int := -3
def chunkIndexRelation : Int := -4

/-- xorshift64, so the bytes have no period that would line up with the chunker's window. -/
def pseudoRandomBytes (count : Nat) : List UInt8 := Id.run do
  let mut state : UInt64 := 0x9E3779B97F4A7C15
  let mut bytes : Array UInt8 := #[]
  for _ in [0:count] do
    state := state ^^^ (state <<< 13)
    state := state ^^^ (state >>> 7)
    state := state ^^^ (state <<< 17)
    bytes := bytes.push (state >>> 32).toUInt8
  return bytes.toList

def greeting : List UInt8 := utf8Bytes "kind 1: the greeting rule set, resolved"
def farewell : List UInt8 := utf8Bytes "kind 1: the farewell rule set, resolved"
def largeContent : List UInt8 := pseudoRandomBytes 120000
def oversizeContent : List UInt8 := pseudoRandomBytes (chunkMaximum + 1)

def chunkRow (space : Nat) (relation : Int) (id content : List UInt8) : Row :=
  { space, relation, version := 0, key := [.bytes id], value := [.bytes content] }

def indexRow (space : Nat) (relation : Int) (address : List UInt8) (endOffset : Int) (chunk : List UInt8) : Row :=
  { space, relation, version := 0, key := [.bytes address, .integer endOffset], value := [.bytes chunk] }

def programRow (space : Nat) (relation : Int) (program kind version : Int) (address : List UInt8) : Row :=
  { space, relation, version := 0, key := [.integer program],
    value := [.integer kind, .integer version, .bytes address] }

def greetingProgram (kind : Int) (address : List UInt8) : Row := programRow 7 programRelation 1 kind 0 address

def endOffsets (table : List (ChunkId × Nat)) : List Nat :=
  (table.foldl (fun (offsets, total) item => (offsets ++ [total + item.2], total + item.2)) ([], 0)).1

def addressOfTable (table : List (ChunkId × Nat)) : List UInt8 := sha512_256 (caibxOf table)

/-- A relation named `program` whose key is not the program heading's. -/
def lookalikeEntry : Entry :=
  { space := 7, relation := 5, version := 0,
    layout := { programLayout with keyColumns := [⟨"program", .bytes⟩] } }

inductive Expected where
  | loaded
  | refused (reason : Refusal)

inductive Step where
  | reset (name : String)
  | schema (name : String) (key value : List UInt8) (added : Bool)
  /-- A row decodes under the catalog so far and the store keeps it (`stored`), or is rejected. -/
  | write (name : String) (key value : List UInt8) (stored : Bool)
  /-- The store drops the row with this key, if any. -/
  | clear (name : String) (key : List UInt8)
  | program (name : String) (key value : List UInt8) (expected : Expected)

def schemaStep (name : String) (entry : Entry) : Step :=
  .schema name entry.row.keyBytes entry.row.valueBytes true

def writeStep (name : String) (row : Row) (stored : Bool) : Step := .write name row.keyBytes row.valueBytes stored

def programStep (name : String) (row : Row) (expected : Expected) : Step :=
  .program name row.keyBytes row.valueBytes expected

/-- The index rows of a table under an address, which a planted case may choose. -/
def indexSteps (name : String) (space : Nat) (relation : Int) (address : List UInt8)
    (table : List (ChunkId × Nat)) : List Step :=
  (table.zip (endOffsets table)).map fun ((id, _), endOffset) =>
    writeStep s!"{name}: index row ending at {endOffset}" (indexRow space relation address endOffset id) true

def chunkSteps (name : String) (space : Nat) (relation : Int) (chunks : List (List UInt8)) : List Step :=
  chunks.zipIdx.map fun (chunk, position) =>
    writeStep s!"{name}: chunk {position}" (chunkRow space relation (sha512_256 chunk) chunk) true

/-- A blob as a writer stores it: its chunks, then its index rows under its address. -/
def blobSteps (name : String) (space : Nat) (chunkRelationId indexRelationId : Int) (content : List UInt8) :
    List Step :=
  chunkSteps name space chunkRelationId (chunkContents content) ++
    indexSteps name space indexRelationId (addressOf content) (tableOf content)

def widest : Int := 2 ^ 64 - 1

def catalogSteps (program chunk index : Int) (suffix : String) : List Step := [
  schemaStep s!"the program relation{suffix}" (entryOf program programLayout),
  schemaStep s!"the chunk relation{suffix}" (entryOf chunk chunkLayout),
  schemaStep s!"the chunk index relation{suffix}" (entryOf index chunkIndexLayout) ]

def greetingAddress : List UInt8 := addressOf greeting
def greetingId : List UInt8 := sha512_256 greeting
def farewellAddress : List UInt8 := addressOf farewell
def largeAddress : List UInt8 := addressOf largeContent
def oversizeTable : List (ChunkId × Nat) := [(sha512_256 oversizeContent, oversizeContent.length)]
def longTable : List (ChunkId × Nat) := [(greetingId, greeting.length + 1)]
def borrowedAddress : List UInt8 := sha512_256 (utf8Bytes "an address whose rows are another index's")

def steps : List Step :=
  [ .reset "programs",
    programStep "a program row before its relation's schema row is undecodable" (greetingProgram 1 greetingAddress)
      (.refused .undecodable) ] ++
  catalogSteps programRelation chunkRelation chunkIndexRelation "" ++
  [ programStep "a program row whose index is absent is refused" (greetingProgram 1 greetingAddress)
      (.refused .indexAbsent) ] ++
  chunkSteps "the greeting blob" 7 chunkRelation (chunkContents greeting) ++
  [ programStep "a chunk without an index is refused" (greetingProgram 1 greetingAddress) (.refused .indexAbsent) ] ++
  indexSteps "the greeting blob" 7 chunkIndexRelation greetingAddress (tableOf greeting) ++
  [ programStep "a program row over its blob loads" (greetingProgram 1 greetingAddress) .loaded,
    programStep "planted: kind 0 is refused" (greetingProgram 0 greetingAddress) (.refused .unknownKind),
    programStep "planted: kind 2, reserved, is refused" (greetingProgram 2 greetingAddress) (.refused .unknownKind),
    programStep "planted: kind -1 is refused" (greetingProgram (-1) greetingAddress) (.refused .unknownKind),
    programStep "planted: the widest kind is refused" (greetingProgram widest greetingAddress)
      (.refused .unknownKind) ] ++
  indexSteps "an index under a 31-byte address" 7 chunkIndexRelation (greetingAddress.take 31) (tableOf greeting) ++
  [ programStep "planted: a 31-byte address is refused" (greetingProgram 1 (greetingAddress.take 31))
      (.refused .addressLength),
    programStep "a 33-byte address is refused" (greetingProgram 1 (greetingAddress ++ [0])) (.refused .addressLength),
    programStep "an empty address is refused" (greetingProgram 1 []) (.refused .addressLength),
    programStep "a program row in another space than its blob is refused"
      (programRow 8 programRelation 1 1 0 greetingAddress) (.refused .indexAbsent),
    programStep "a later program version over the same blob loads"
      (programRow 7 programRelation 1 1 3 greetingAddress) .loaded ] ++
  indexSteps "another index's rows under a borrowed address" 7 chunkIndexRelation borrowedAddress (tableOf greeting) ++
  [ programStep "planted: an index that does not hash to the program row's address is refused"
      (programRow 7 programRelation 2 1 0 borrowedAddress) (.refused .addressMismatch),
    writeStep "an index row whose chunk id is 31 bytes"
      (indexRow 7 chunkIndexRelation (addressOf (utf8Bytes "short id")) 8 (greetingId.take 31)) true,
    programStep "an index row whose chunk id is not 32 bytes is refused"
      (programRow 7 programRelation 2 1 0 (addressOf (utf8Bytes "short id"))) (.refused .indexMalformed) ] ++
  indexSteps "the farewell blob" 7 chunkIndexRelation farewellAddress (tableOf farewell) ++
  [ writeStep "the farewell chunk id holding the greeting content"
      (chunkRow 7 chunkRelation (sha512_256 farewell) greeting) true,
    programStep "planted: a chunk whose content does not hash to its id is refused"
      (programRow 7 programRelation 2 1 0 farewellAddress) (.refused .chunkMismatch) ] ++
  chunkSteps "the farewell blob" 7 chunkRelation (chunkContents farewell) ++
  [ programStep "the farewell blob loads once its chunk holds its own content"
      (programRow 7 programRelation 2 1 0 farewellAddress) .loaded ] ++
  indexSteps "an index that gives the greeting chunk one byte too many" 7 chunkIndexRelation
    (addressOfTable longTable) longTable ++
  [ programStep "a chunk shorter than its index size is refused"
      (programRow 7 programRelation 3 1 0 (addressOfTable longTable)) (.refused .chunkLength) ] ++
  blobSteps "the large blob" 7 chunkRelation chunkIndexRelation largeContent ++
  [ programStep "a program over the large blob of several chunks loads"
      (programRow 7 programRelation 4 1 0 largeAddress) .loaded,
    .clear "the large blob's chunk 1 is cleared"
      (chunkRow 7 chunkRelation (sha512_256 ((chunkContents largeContent).getD 1 [])) []).keyBytes,
    programStep "planted: an index that names a missing chunk is refused"
      (programRow 7 programRelation 4 1 0 largeAddress) (.refused .chunkAbsent) ] ++
  chunkSteps "an oversize chunk" 7 chunkRelation [oversizeContent] ++
  indexSteps "an index of one chunk over the maximum size" 7 chunkIndexRelation (addressOfTable oversizeTable)
    oversizeTable ++
  [ programStep "planted: a chunk over the maximum size is refused"
      (programRow 7 programRelation 5 1 0 (addressOfTable oversizeTable)) (.refused .chunkOversize) ] ++
  blobSteps "the same content chunked by desync's rule" 7 chunkRelation chunkIndexRelation oversizeContent ++
  [ programStep "the same content chunked by desync's rule loads"
      (programRow 7 programRelation 5 1 0 (addressOf oversizeContent)) .loaded,
    programStep "a row of the chunk relation is not a program" (chunkRow 7 chunkRelation greetingId greeting)
      (.refused .notProgram),
    .schema "a relation named program with another key" lookalikeEntry.row.keyBytes lookalikeEntry.row.valueBytes
      true,
    programStep "a row of a relation named program with another key is not a program"
      { space := 7, relation := 5, version := 0, key := [.bytes [1]],
        value := [.integer 1, .integer 0, .bytes greetingAddress] }
      (.refused .notProgram),
    writeStep "a chunk row before its relation's schema row is rejected" (chunkRow 7 (-10) greetingId greeting) false,
    .reset "programs at other relation ids" ] ++
  catalogSteps (-9) (-10) (-11) " at another id" ++
  blobSteps "the greeting blob" 7 (-10) (-11) greeting ++
  [ programStep "a program loads whatever ids its schema rows give" (programRow 7 (-9) 1 1 0 greetingAddress)
      .loaded ]

inductive Outcome where
  | reset
  | added
  | refused
  | stored
  | rejected
  | cleared
  | loaded (program : Program)
  | notLoaded (reason : Refusal)

structure State where
  catalog : Catalog := []
  rows : Rows := []

def replay (state : State) : List Step → List Outcome
  | [] => []
  | .reset _ :: rest => .reset :: replay {} rest
  | .schema _ key value _ :: rest =>
      match addSchemaRow state.catalog key value with
      | some catalog => .added :: replay { state with catalog } rest
      | none => .refused :: replay state rest
  | .write _ key value _ :: rest =>
      match decodeRow state.catalog key value with
      | some row => .stored :: replay { state with rows := writeRow state.rows row } rest
      | none => .rejected :: replay state rest
  | .clear _ key :: rest => .cleared :: replay { state with rows := clearKey state.rows key } rest
  | .program _ key value _ :: rest =>
      match loadProgram state.catalog state.rows key value with
      | .ok program => .loaded program :: replay state rest
      | .error reason => .notLoaded reason :: replay state rest

def Step.holds : Step → Outcome → Bool
  | .reset _, .reset => true
  | .schema _ _ _ true, .added => true
  | .schema _ _ _ false, .refused => true
  | .write _ _ _ true, .stored => true
  | .write _ _ _ false, .rejected => true
  | .clear _ _, .cleared => true
  | .program _ _ _ .loaded, .loaded _ => true
  | .program _ _ _ (.refused expected), .notLoaded reason => expected == reason
  | _, _ => false

def Step.name : Step → String
  | .reset name | .schema name _ _ _ | .write name _ _ _ | .clear name _ | .program name _ _ _ => name

def outcomes : List Outcome := replay {} steps

end Hidama.StoreProgramCases
