import Hidama.PositionalKey
/-!
# hidama — proximity ownership by nested Morton cells, hair to solar system

An island goes to the present player closest to it in Morton terms. The coordinates are absolute Int64
µm, so the scene is the whole Int64 cube, about 120 AU a side; there is no world box and no clamp. The
only parts used are the `PositionalKey` encoder and its cell geometry (ported from
contract-spatial-oracle `MortonCell.lean`):

* **Nested cells.** Level 0's scene is the Int64 cube. A point's 30-bit code in a scene names its
  depth-10 child cell; `childScene` is the Morton → AABB converter (`morton3DInverse`, `cellOrigin`,
  the denormalisation), and that cell is the next level's scene. Seven levels hold all 64 bits per
  axis. Every side is a power of two, so `normalizeCoord` is exact bit extraction.
* **Depth.** Two points' shared depth is the number of leading bits per axis their nested codes share:
  10 per equal level, then the shared triples of the first different code (`sharedDepth`).
* **Radius.** A player is a candidate at shared depth ≥ `radiusDepth` (44: cells of 2^20 µm, 1.05 m).
  Its presence row keyed by the concatenated codes is then in one FDB range on that prefix.
* **Rank.** Deeper first, then the smaller gap between the concatenated codes, then the lower id. The
  current owner keeps the island until a challenger is `hysteresis` depths deeper. A holder pins the
  island; with no candidate the server (0) owns it.

netphysd's `NetphysProximity.h` is the bit-exact fast form: per-axis leading zeros of the xor of the
offset coordinates, and the 192-bit interleaved key, whose gaps order the same as the concatenated
codes'. `proximity_differential` and the page's `net/proximity-gate.mjs` assert this file's
`vectorHash` over the same seeded vectors.
-/

namespace Hidama.Proximity

open Hidama.PositionalKey

structure Point where
  x : Int
  y : Int
  z : Int
  deriving Repr, BEq

/-- A cubic scene: min corner and side, in µm. -/
structure Scene where
  x : Int
  y : Int
  z : Int
  side : Int

/-- Level 0: the whole Int64 µm cube. -/
def int64Scene : Scene := ⟨-(2 ^ 63), -(2 ^ 63), -(2 ^ 63), 2 ^ 64⟩
/-- Seven 30-bit levels hold 64 bits per axis (6 × 10 + 4). -/
def levels : Nat := 7
def bitsAt (k : Nat) : Nat := if k + 1 < levels then 10 else 4
/-- Depth 44: cells of 2^20 µm (1.05 m). -/
def radiusDepth : Nat := 44
def hysteresisDepths : Nat := 2

/-- A point's 30-bit code in a scene. -/
def codeIn (p : Point) (s : Scene) : Nat :=
  morton3D (normalizeCoord p.x s.x s.side) (normalizeCoord p.y s.y s.side) (normalizeCoord p.z s.z s.side)

/-- Morton → AABB: the depth-10 cell `code` names inside scene `s`, as the next scene. -/
def childScene (s : Scene) (code : Nat) : Scene :=
  let (nx, ny, nz) := morton3DInverse code
  let low (base : Int) (n : Nat) : Int := base + (cellOrigin n 10 : Int) * s.side / 1024
  ⟨low s.x nx, low s.y ny, low s.z nz, s.side / 1024⟩

/-- The nested codes of a point, level 0 first. -/
def nestedCodes (p : Point) : List Nat := Id.run do
  let mut scene := int64Scene
  let mut codes : List Nat := []
  for _ in [0:levels] do
    let code := codeIn p scene
    codes := codes ++ [code]
    scene := childScene scene code
  return codes

/-- Depth of the longest shared prefix of two 30-bit codes, in whole triples (10 = equal). -/
def sharedDepth (a b : Nat) : Nat :=
  let x := a ^^^ b
  if x = 0 then 10 else (30 - (Nat.log2 x + 1)) / 3

/-- Leading bits per axis two points share, 0 to 64. -/
def depthBetween (a b : Point) : Nat := Id.run do
  let mut depth := 0
  let mut k := 0
  for (ca, cb) in (nestedCodes a).zip (nestedCodes b) do
    if ca == cb then
      depth := depth + bitsAt k
      k := k + 1
    else
      return depth + min (sharedDepth ca cb) (bitsAt k)
  return depth

/-- The concatenated codes as one number, for the tie-break gap. -/
def keyOf (p : Point) : Nat := (nestedCodes p).foldl (fun acc c => acc * 2 ^ 30 + c) 0

structure Pick where
  player : Nat
  depth : Nat
  gap : Nat

def Pick.better (c b : Pick) : Bool :=
  c.depth > b.depth || (c.depth == b.depth && (c.gap < b.gap || (c.gap == b.gap && c.player < b.player)))

/-- One island's owner this pass; 0 is the server. -/
def pickOwner (island : Point) (players : List (Nat × Point)) (current holder : Nat)
    (radius : Nat := radiusDepth) (hysteresis : Nat := hysteresisDepths) : Nat :=
  if holder ≠ 0 then holder else
  let centreKey := keyOf island
  let pick (entry : Nat × Point) : Pick :=
    let k := keyOf entry.2
    ⟨entry.1, depthBetween island entry.2, if k ≥ centreKey then k - centreKey else centreKey - k⟩
  let best := players.foldl (fun acc entry =>
    let candidate := pick entry
    if candidate.depth < radius then acc else
    match acc with
    | none => some candidate
    | some b => if candidate.better b then some candidate else some b) none
  let fallback := (best.map (·.player)).getD 0
  match players.find? (fun entry => entry.1 == current) with
  | some entry =>
    let held := pick entry
    let kept := current ≠ 0 && held.depth ≥ radius &&
      !(match best with
        | some b => b.player != current && b.depth ≥ held.depth + hysteresis
        | none => false)
    if kept then current else fallback
  | none => fallback

-- ── the seeded vectors shared with netphysd and the page ────────────────────────────────────────

/-- 64-bit LCG (Knuth MMIX constants); the output is the state's top 48 bits. -/
def lcgNext (s : Nat) : Nat := (s * 6364136223846793005 + 1442695040888963407) % 2 ^ 64

def fnvByte (h b : Nat) : Nat := ((h ^^^ b) * 1099511628211) % 2 ^ 64

/-- FNV-1a 64 over each pick's 4 little-endian bytes, for 4096 vectors from state 1. -/
def vectorHash (radius hysteresis : Nat) : Nat := Id.run do
  let mut s := 1
  let mut h := 14695981039346656037
  for _ in [0:4096] do
    let mut draws : Array Nat := #[]
    -- island x, y, z; count; up to 4 players x 3; current; holder
    s := lcgNext s; draws := draws.push (s >>> 16)
    s := lcgNext s; draws := draws.push (s >>> 16)
    s := lcgNext s; draws := draws.push (s >>> 16)
    let spread (d r : Nat) : Int := (d % r : Nat) - (r / 2 : Nat)
    let island : Point := ⟨spread draws[0]! 16000000, spread draws[1]! 4000000, spread draws[2]! 16000000⟩
    s := lcgNext s
    let count := (s >>> 16) % 5
    let mut players : List (Nat × Point) := []
    for player in [1:count + 1] do
      s := lcgNext s; let dx := spread (s >>> 16) 1200000
      s := lcgNext s; let dy := spread (s >>> 16) 1200000
      s := lcgNext s; let dz := spread (s >>> 16) 1200000
      players := players ++ [(player, ⟨island.x + dx, island.y + dy, island.z + dz⟩)]
    s := lcgNext s
    let current := (s >>> 16) % 6
    s := lcgNext s
    let holder := if (s >>> 16) % 10 == 0 then 9 else 0
    let owner := pickOwner island players current holder radius hysteresis
    for b in [0:4] do
      h := fnvByte h ((owner >>> (8 * b)) % 256)
  return h

-- ── controls ──────────────────────────────────────────────────────────────────────────────────

private def m (x y z : Int) : Point := ⟨x * 1000, y * 1000, z * 1000⟩ -- millimetres to µm
private def centre : Point := m 100 100 100
private def au : Int := 149597870700 * 1000000 -- one astronomical unit in µm

#guard depthBetween centre centre == 64
#guard depthBetween centre (m 900 100 100) == 44
#guard depthBetween ⟨au, 0, 0⟩ ⟨au + 1, 0, 0⟩ ≥ 60 -- one µm apart at 1 AU: no clamp
#guard pickOwner ⟨au, 0, 0⟩ [(1, ⟨au + 300000, 0, 0⟩)] 0 0 == 1 -- 0.3 m away at 1 AU
#guard pickOwner centre [(1, m 900 100 100), (2, m 150 100 100)] 0 0 == 2
#guard pickOwner centre [(1, m 40000 0 0)] 0 0 == 0
#guard pickOwner centre [(1, m 500 100 100), (2, m 200 100 100)] 1 0 == 1 -- one depth deeper: kept
#guard pickOwner centre [(1, m 500 100 100), (2, m 200 100 100)] 1 0 radiusDepth 0 == 2 -- control
#guard pickOwner centre [(1, m 900 100 100), (2, ⟨100100, 100000, 100000⟩)] 1 0 == 2
#guard pickOwner centre [(3, m 300 100 100), (2, m 300 100 100)] 0 0 == 2 -- exact tie: lower id
#guard pickOwner centre [(2, centre)] 0 7 == 7
#guard pickOwner centre [] 1 0 == 0

/-- The seeded-vector hash netphysd and the page assert; each planted change must move it. -/
def expectedVectorHash : Nat := 11717513244170473300
#guard vectorHash radiusDepth hysteresisDepths == expectedVectorHash
#guard vectorHash radiusDepth 0 != expectedVectorHash -- planted: no hysteresis
#guard vectorHash (radiusDepth - 1) hysteresisDepths != expectedVectorHash -- planted: a wider radius

end Hidama.Proximity
