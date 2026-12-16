import Hidama.StoreProgramCases
import Hidama.StoreCases
/-!
# hidama — the large blob of the programs corpus as a desync chunk store (`lake exe store-desync-export <dir>`)

Writes what CI hands to desync itself: `content.bin`, the spec's `spec.caibx`, `planted.caibx` (the
first end offset one byte late), `chunk-sizes` for `desync make -m`, and each chunk's plaintext at
`plain/<first 4 hex digits of id>/<id>`. CI compresses each to `<id4>/<id>.cacnk` with zstd, the path
rule of desync's local chunk store. Lean has no zstd, so the spec writes plaintext.
-/
namespace Hidama.StoreDesyncExport

open Hidama.ProgramStore Hidama.Casync Hidama.StoreCases

def writeBytes (path : System.FilePath) (bytes : List UInt8) : IO Unit :=
  IO.FS.writeBinFile path (ByteArray.mk bytes.toArray)

/-- One byte moves from chunk 1 into chunk 0, so every later end offset stays where it was. -/
def plantedTable : List (ChunkId × Nat) → List (ChunkId × Nat)
  | first :: second :: rest => (first.1, first.2 + 1) :: (second.1, second.2 - 1) :: rest
  | table => table

def run (directory : System.FilePath) : IO Unit := do
  let content := StoreProgramCases.largeContent
  let table := tableOf content
  IO.FS.createDirAll directory
  writeBytes (directory / "content.bin") content
  writeBytes (directory / "spec.caibx") (caibxOf table)
  writeBytes (directory / "planted.caibx") (caibxOf (plantedTable table))
  IO.FS.writeFile (directory / "chunk-sizes")
    s!"{chunkMinimum / 1024}:{chunkAverage / 1024}:{chunkMaximum / 1024}\n"
  for chunk in chunkContents content do
    let id := hexOf (sha512_256 chunk)
    let folder := directory / "plain" / (id.take 4).toString
    IO.FS.createDirAll folder
    writeBytes (folder / id) chunk

end Hidama.StoreDesyncExport

def main (arguments : List String) : IO UInt32 := do
  match arguments with
  | [directory] => Hidama.StoreDesyncExport.run directory; return 0
  | _ => IO.eprintln "usage: lake exe store-desync-export <dir>"; return 2
