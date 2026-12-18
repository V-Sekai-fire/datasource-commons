import Cube.Uses
open Cube.Uses
def main : IO Unit := do
  for r in islandRows 256 do
    let lines := (islandCells GROUND r).map fun c =>
      let (x, y, z) := cellPosition c
      let s (f : Float) : String := toString (f * 1.0e9).round.toInt64.toInt
      s!"{s x} {s y} {s z} 1000000000 0 0 0 0 0 0 0 0 0"
    IO.FS.writeFile s!"island{r.first / 64}.txt" (String.intercalate "\n" lines.toList ++ "\n")
