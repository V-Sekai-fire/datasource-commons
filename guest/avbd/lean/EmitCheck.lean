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
    let r := rdB w.s (o + ROTATION)
    let c2 := r.c2
    let (m00, m10, m20, m01, m11, m21, m02, m12, m22) := (r.c0.x, r.c0.y, r.c0.z, r.c1.x, r.c1.y, r.c1.z, c2.x, c2.y, c2.z)
    let trace := m00 + m11 + m22
    let (qw, qx, qy, qz) :=
      if trace > 0.0 then
        let k := 2.0 * (trace + 1.0).sqrt
        (0.25 * k, (m21 - m12) / k, (m02 - m20) / k, (m10 - m01) / k)
      else if m00 > m11 && m00 > m22 then
        let k := 2.0 * (1.0 + m00 - m11 - m22).sqrt
        ((m21 - m12) / k, 0.25 * k, (m01 + m10) / k, (m02 + m20) / k)
      else if m11 > m22 then
        let k := 2.0 * (1.0 + m11 - m00 - m22).sqrt
        ((m02 - m20) / k, (m01 + m10) / k, 0.25 * k, (m12 + m21) / k)
      else
        let k := 2.0 * (1.0 + m22 - m00 - m11).sqrt
        ((m10 - m01) / k, (m02 + m20) / k, (m12 + m21) / k, 0.25 * k)
    let sign := if qw < 0.0 then -1.0 else 1.0
    for x in [qw, qx, qy, qz] do b := pushU64 b (x * sign).toBits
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
