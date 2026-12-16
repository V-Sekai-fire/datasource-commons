import Cube.Uses
open Cube.Uses
/-- Prints the ground scene as seed rows, "island gid x_um y_um z_um qw qx qy qz" (fork tools/seed.cpp
    SEED_SCENE): island k's cubes are gids 1..count, at their slots, in absolute micrometres. -/
def main : IO Unit := do
  let rows := islandRows 256
  for k in [0:rows.size] do
    let cells := islandCells GROUND rows[k]!
    for i in [0:cells.size] do
      let (x, y, z) := cellPosition cells[i]!
      let um (f : Float) : Int := (f * 1.0e6).round.toInt64.toInt
      IO.println s!"{k} {i + 1} {um x} {um y} {um z} 1 0 0 0"
