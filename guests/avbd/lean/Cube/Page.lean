import Cube.Engine

/-! The engine for a browser page: the same tick and frame as netphysd's guest (Cube/Guest.lean), one world held
    here between calls, so the page runs the solve for the cubes it controls (the owner-client relay). -/

-- Option: a World has no Inhabited instance for the ref; the first tick starts the guest's scene (16 cubes).
initialize world : IO.Ref (Option Cube.World) ← IO.mkRef none
initialize tickNumber : IO.Ref Nat ← IO.mkRef 0

/-- Applies one input buffer of ops (the guest's 64-byte op format), steps once, returns the frame. -/
@[export cube_page_tick] def pageTick (input : ByteArray) : IO ByteArray := do
  let w := Cube.tick ((← world.get).getD (Cube.reset 16 0)) input
  let t ← tickNumber.modifyGet (fun t => (t, t + 1))
  world.set (some w)
  return Cube.emit w t
