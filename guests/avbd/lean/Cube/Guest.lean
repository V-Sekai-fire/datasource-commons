import Cube.Engine

@[extern "netphys_tick"] opaque netphysTick (out : @& ByteArray) (cap : USize) : IO ByteArray

partial def loop (w : Cube.World) (t : Nat) : IO Unit := do
  let input ← netphysTick (Cube.emit w t) (8 + 256 * 64).toUSize
  loop (Cube.tick w input) (t + 1)

-- Island sleep on: a resting island costs nothing, so a space of many islands keeps its tick.
@[export cube_guest_run] def run (_u : Unit) : IO Unit := loop { Cube.reset 16 0 with sleep := true } 0
