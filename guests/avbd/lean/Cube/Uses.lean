/-!
# Smart objects: a scene is a user using an object's interaction

The Sims model, as data (from `smart-object/chair` c9e6245). An object is its parts plus the interactions it
advertises, each with a slot; a user carries its own pose per interaction, relative to the slot. A scene is "the
user uses the object's interaction", so neither the engine nor netphysd holds a branch per scene. Cells are
half-cube steps across (x, z) and levels up; every value here maps one to one onto a logic-store relation.

The ground is an object with no parts that advertises `rest` slots in 2D Morton order. A cube resting on it is a
user. A block of 64 slots is a Morton prefix cell (an 8 × 8 square), so it is one island under the 124-cube cap.
-/

namespace Cube.Uses

abbrev Cell := Int × Int × Int

structure Advert where
  interaction : String
  slot : Cell
  facing : Nat

structure SmartObject where
  name : String
  parts : Array Cell
  adverts : Array Advert

structure Pose where
  interaction : String
  parts : Array Cell

/-- A quarter turn about +y, k times (exact on the half-cube grid). -/
def turnCell (k : Nat) (c : Cell) : Cell :=
  let (x, y, z) := c
  match k % 4 with
  | 0 => (x, y, z) | 1 => (z, y, -x) | 2 => (-x, y, -z) | _ => (-z, y, x)

def addCell (a b : Cell) : Cell := (a.1 + b.1, a.2.1 + b.2.1, a.2.2 + b.2.2)

/-- The user's cells when it takes `pose` at advert `ad` of an object at `anchor`, turned `turn`. -/
def useAdvert (anchor : Cell) (turn : Nat) (ad : Advert) (pose : Pose) : Array Cell :=
  pose.parts.map fun c => addCell anchor (turnCell turn (addCell ad.slot (turnCell ad.facing c)))

/-- Every user of `pose`'s interaction, one per matching advert, in advert order. -/
def usesAll (obj : SmartObject) (anchor : Cell) (turn : Nat) (pose : Pose) : Array (Array Cell) :=
  (obj.adverts.filter (·.interaction == pose.interaction)).map (useAdvert anchor turn · pose)

/-- The cell's centre in metres, Y-up: 0.105 m per half-cube step across, 0.205 m per level, resting on y = 0. -/
def cellPosition (c : Cell) : Float × Float × Float :=
  (Float.ofInt c.1 * 0.105, 0.105 + Float.ofInt c.2.1 * 0.205, Float.ofInt c.2.2 * 0.105)

/-- The even bits of n: the x index of a 2D Morton code (the odd bits, `n >>> 1`, give z). -/
def compact1by1 (n : Nat) : Nat := Id.run do
  let mut out := 0
  for b in [0:32] do
    out := out ||| (((n >>> (2 * b)) &&& 1) <<< b)
  return out

/-- The slot pitch: 5 half-cube steps (0.525 m), so resting cubes never touch. -/
def PITCH : Int := 5

def ground (slots : Nat) (slotOf : Nat → Int × Int) : SmartObject :=
  { name := "ground", parts := #[],
    adverts := (Array.range slots).map fun j =>
      let (x, z) := slotOf j
      { interaction := "rest", slot := (x * PITCH, 0, z * PITCH), facing := 0 } }

def mortonSlot (j : Nat) : Int × Int := ((compact1by1 j : Nat), (compact1by1 (j >>> 1) : Nat))

def GROUND : SmartObject := ground 256 mortonSlot
def REST : Pose := { interaction := "rest", parts := #[(0, 0, 0)] }
/-- Centres the 16 × 16 slots on the origin (−38 ≈ −7.5 × 5). -/
def GROUND_ANCHOR : Cell := (-38, 0, -38)

/-- An island's row: the object, the interaction, its first advert and how many. -/
structure IslandRow where
  object : String
  interaction : String
  first : Nat
  count : Nat
  deriving Inhabited

/-- Islands as Morton prefix cells of `cells` slots: blocks of 64, the largest under the 124 cap. -/
def islandRows (slots : Nat) : Array IslandRow :=
  (Array.range ((slots + 63) / 64)).map fun k => ⟨"ground", "rest", 64 * k, min 64 (slots - 64 * k)⟩

/-- The cells of one island: its users of the ground's rest, one cube each. -/
def islandCells (obj : SmartObject) (row : IslandRow) : Array Cell :=
  ((usesAll obj GROUND_ANCHOR 0 REST).extract row.first (row.first + row.count)).flatMap id

structure Box where
  minX : Int
  maxX : Int
  minZ : Int
  maxZ : Int
  deriving Repr, BEq, Inhabited

def boxOf (cells : Array Cell) : Box :=
  cells.foldl (fun b c => ⟨min b.minX c.1, max b.maxX c.1, min b.minZ c.2.2, max b.maxZ c.2.2⟩)
    ⟨cells[0]!.1, cells[0]!.1, cells[0]!.2.2, cells[0]!.2.2⟩

def distinct (cells : Array Cell) : Bool :=
  (cells.toList.eraseDups).length == cells.size

/-- An island is an 8 × 8 square: 64 distinct cells on the pitch inside a 7-pitch box. -/
def isSquare (cells : Array Cell) : Bool :=
  let b := boxOf cells
  distinct cells && b.maxX - b.minX == 7 * PITCH && b.maxZ - b.minZ == 7 * PITCH

def disjoint (a b : Box) : Bool := a.maxX < b.minX || b.maxX < a.minX || a.maxZ < b.minZ || b.maxZ < a.minZ

/-- The scene's checks: all cells distinct and on level 0, every island a square, no two islands' boxes meet. -/
def groundPasses (obj : SmartObject) (slots : Nat) : Bool :=
  let rows := islandRows slots
  let islands := rows.map (islandCells obj)
  let boxes := islands.map boxOf
  distinct (islands.flatMap id) && (islands.flatMap id).all (·.2.1 == 0) && islands.all isSquare &&
    (List.range boxes.size).all fun i => (List.range boxes.size).all fun j => i == j || disjoint boxes[i]! boxes[j]!

#guard (islandRows 256).size == 4
#guard (islandCells GROUND (islandRows 256)[0]!).size == 64
#guard groundPasses GROUND 256
-- Planted: slots in row order. The first 64 make a 16 × 4 strip, not a square, and the check must fail.
#guard !groundPasses (ground 256 fun j => ((j % 16 : Nat), (j / 16 : Nat))) 256
-- Planted: a pitch of 0 stacks every cube in one cell.
#guard !groundPasses { GROUND with adverts := GROUND.adverts.map fun a => { a with slot := (0, 0, 0) } } 256

end Cube.Uses
