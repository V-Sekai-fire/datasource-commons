import Cube.Engine
open Cube
def emitRef (w : World) (tickNumber : Nat) : ByteArray := Id.run do
  let mut b := ByteArray.emptyWithCapacity (32 + 64 * w.count)
  b := pushU32 b 0x314F504E
  b := pushU32 b tickNumber
  b := pushU32 b w.count
  b := pushU32 b w.count
  b := pushU64 b (digest w)
  b := pushU64 b w.contactsLastStep.toUInt64
  for i in [0:w.count] do
    let o := i * BS
    for k in [0:3] do
      b := pushU64 b (w.s.get! (o + k)).toBits
    let q := rdQ w.s (o + 3)
    let inv := F_1_0 / (q.w * q.w + q.x * q.x + q.y * q.y + q.z * q.z).sqrt
    b := pushU64 b (q.w * inv).toBits
    b := pushU64 b (q.x * inv).toBits
    b := pushU64 b (q.y * inv).toBits
    b := pushU64 b (q.z * inv).toBits
    b := pushU32 b (i + 1)
    b := pushU32 b ((if w.forced[i]! then 2 else 0) ||| (w.island[i]! <<< 8))
  return b
def main : IO Unit := do
  let mut bad := 0
  for (c, l) in [(16, 0), (64, 6), (8, 5)] do
    let mut w := Cube.reset c l 1
    for t in [0:120] do
      w := Cube.step w
      if (emit w t).toList != (emitRef w t).toList then bad := bad + 1
  IO.println s!"emit mismatches: {bad}"
