import Hidama.Types
/-
  Hidama.Storage — a pure model of the FDB-shaped Storage port.

  A committed store is a key-sorted assoc list. A transaction is a base snapshot
  plus a write overlay and a read-set, so commit can model strict serializability
  abstractly: it validates the read-set against the live store before applying.
-/

namespace Hidama

namespace Storage

/-- Unsigned byte comparison, lifted from `Nat` to avoid any `Ord UInt8` dependency. -/
def byteCmp (a b : UInt8) : Ordering :=
  if a.toNat < b.toNat then Ordering.lt
  else if a.toNat > b.toNat then Ordering.gt
  else Ordering.eq

/-- Lexicographic key order: shorter is a prefix and thus smaller. -/
def keyCompare : Key → Key → Ordering
  | [], [] => Ordering.eq
  | [], _ :: _ => Ordering.lt
  | _ :: _, [] => Ordering.gt
  | a :: as, b :: bs =>
    match byteCmp a b with
    | Ordering.eq => keyCompare as bs
    | o => o

def keyEq (a b : Key) : Bool := a == b

def keyLt (a b : Key) : Bool :=
  match keyCompare a b with | Ordering.lt => true | _ => false

def keyLe (a b : Key) : Bool :=
  match keyCompare a b with | Ordering.gt => false | _ => true

/-- The committed store: an assoc list kept sorted by `keyCompare`. -/
abbrev Store := List (Key × Val)

def Store.get : Store → Key → Option Val
  | [], _ => none
  | (k', v) :: rest, k => if keyEq k k' then some v else Store.get rest k

/-- Sorted insert; an existing key is replaced in place, preserving order. -/
def Store.set : Store → Key → Val → Store
  | [], k, v => [(k, v)]
  | (k', v') :: rest, k, v =>
    match keyCompare k k' with
    | Ordering.lt => (k, v) :: (k', v') :: rest
    | Ordering.eq => (k, v) :: rest
    | Ordering.gt => (k', v') :: Store.set rest k v

def Store.clear : Store → Key → Store
  | [], _ => []
  | (k', v') :: rest, k =>
    if keyEq k k' then rest else (k', v') :: Store.clear rest k

/-- Add a carry down a little-endian byte list once the other operand is spent. -/
def leCarry : UInt8 → List UInt8 → List UInt8
  | c, [] => if c == 0 then [] else [c]
  | c, y :: ys =>
    let s := y.toNat + c.toNat
    UInt8.ofNat (s % 256) :: leCarry (UInt8.ofNat (s / 256)) ys

/-- Little-endian add with incoming carry; a final carry extends the result. -/
def leAddc : UInt8 → List UInt8 → List UInt8 → List UInt8
  | c, [], ys => leCarry c ys
  | c, x :: xs, ys =>
    match ys with
    | [] => leCarry c (x :: xs)
    | y :: ys' =>
      let s := x.toNat + y.toNat + c.toNat
      UInt8.ofNat (s % 256) :: leAddc (UInt8.ofNat (s / 256)) xs ys'

def leAdd (a b : Val) : Val := leAddc 0 a b

/-- A write overlay entry of `none` records a clear of that key. -/
abbrev Overlay := List (Key × Option Val)

/-- Most-recent write wins; the outer `Option` says whether the key is in the overlay. -/
def overlayGet : Overlay → Key → Option (Option Val)
  | [], _ => none
  | (k', ov) :: rest, k => if keyEq k k' then some ov else overlayGet rest k

/-- Fold an overlay (oldest first) onto a store. -/
def applyOverlay : Store → Overlay → Store
  | s, [] => s
  | s, (k, some v) :: rest => applyOverlay (Store.set s k v) rest
  | s, (k, none) :: rest => applyOverlay (Store.clear s k) rest

def valEqOpt : Option Val → Option Val → Bool
  | none, none => true
  | some a, some b => a == b
  | _, _ => false

/-- A read-set key conflicts when the live store disagrees with the read snapshot. -/
def conflicts (base live : Store) (readSet : List Key) : Bool :=
  readSet.any (fun k => ! valEqOpt (Store.get base k) (Store.get live k))

structure Txn where
  base : Store
  overlay : Overlay
  readSet : List Key

def txnBegin (s : Store) : Txn := { base := s, overlay := [], readSet := [] }

/-- Read the transaction view: overlay first (a cleared key reads as absent), then base. -/
def Txn.get (t : Txn) (k : Key) : Option Val :=
  match overlayGet t.overlay k with
  | some ov => ov
  | none => Store.get t.base k

/-- A tracked read records the key so `commit` can validate it. -/
def Txn.read (t : Txn) (k : Key) : Option Val × Txn :=
  (t.get k, { t with readSet := k :: t.readSet })

def Txn.set (t : Txn) (k : Key) (v : Val) : Txn :=
  { t with overlay := (k, some v) :: t.overlay }

def Txn.clear (t : Txn) (k : Key) : Txn :=
  { t with overlay := (k, none) :: t.overlay }

def Txn.atomicAdd (t : Txn) (k : Key) (addend : Val) : Txn :=
  t.set k (leAdd ((t.get k).getD []) addend)

/-- Materialize the transaction view as a sorted store. -/
def Txn.view (t : Txn) : Store := applyOverlay t.base t.overlay.reverse

/-- Sorted key/value pairs with key in the half-open range `[lo, hi)`. -/
def Txn.getRange (t : Txn) (lo hi : Key) : List (Key × Val) :=
  t.view.filter (fun kv => keyLe lo kv.1 && keyLt kv.1 hi)

/-- Commit against the live store: conflict if a read-set key moved, else apply the overlay. -/
def Txn.commit (t : Txn) (live : Store) : CommitResult × Store :=
  if conflicts t.base live t.readSet then
    (CommitResult.conflict, live)
  else
    (CommitResult.ok, applyOverlay live t.overlay.reverse)

@[simp] theorem keyEq_refl (k : Key) : keyEq k k = true := by
  unfold keyEq; exact beq_self_eq_true k

/-- Get-after-set returns the value just written. -/
theorem get_set_eq (t : Txn) (k : Key) (v : Val) :
    Txn.get (Txn.set t k v) k = some v := by
  simp [Txn.get, Txn.set, overlayGet]

/-- A conflict-free commit succeeds and applies every overlay write to the live store. -/
theorem commit_ok_applies (t : Txn) (live : Store)
    (h : conflicts t.base live t.readSet = false) :
    Txn.commit t live = (CommitResult.ok, applyOverlay live t.overlay.reverse) := by
  simp [Txn.commit, h]

end Storage
end Hidama
