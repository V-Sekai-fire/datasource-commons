import Hidama.Types
/-!
# hidama — M0 value codec model (spec)

The information-theoretically-minimal stored value: positional, schema-driven, zero per-field
metadata within a catalog version (RFD §"Encoding: the information-theoretic optimum"). A heading
is a list of attribute *domains*; a tuple of attribute values is bit-packed to each domain's
minimum (bool → 1 bit, domain of N → ⌈log₂N⌉ bits), the catalog version carried once as a prefix,
and the whole byte-aligned a single time at the end (≤7 slack bits per tuple). Core Lean only.

Parked: the relational store v1 stores values as FDB tuple-layer tuples (`Hidama/RelationalStore.lean`),
because round trips dominate cost and any FDB client must read them. No spec uses this codec.
-/

namespace Hidama.ValueCodec

/-- The packed form is a bit string; `encode` byte-aligns it so the stored `List UInt8` is just
    this chunked into octets. Keeping the model at the bit level is what makes minimality provable. -/
abbrev Bits := List Bool

/-- An attribute domain. `bool` is the 1-bit case; `bnat w` is a bounded nat in `[0, 2^w)`. -/
inductive Dom where
  | bool
  | bnat (width : Nat)
  deriving DecidableEq, Repr

/-- Minimum bits for one attribute — by construction equal to ⌈log₂|domain|⌉ (see `width_is_ceil_log2`). -/
def Dom.width : Dom → Nat
  | .bool => 1
  | .bnat w => w

/-- Domain cardinality |Dᵢ|, used only to state the ⌈log₂|domain|⌉ bound honestly. -/
def Dom.card : Dom → Nat
  | .bool => 2
  | .bnat w => 2 ^ w

/-- A relation heading: attribute domains in positional order, no names or tags. -/
abbrev Heading := List Dom

/-- Σ of per-attribute minimum widths — the no-metadata payload size. -/
def sumWidths : Heading → Nat
  | [] => 0
  | d :: ds => d.width + sumWidths ds

/-! ## Bit ↔ nat primitives (LSB first). -/

/-- `w` bits of `n`, least-significant first; length is exactly `w`. -/
def natToBits : Nat → Nat → Bits
  | 0, _ => []
  | w + 1, n => (n % 2 == 1) :: natToBits w (n / 2)

def bitsToNat : Bits → Nat
  | [] => 0
  | b :: bs => b.toNat + 2 * bitsToNat bs

/-- Split exactly `w` bits off the front, or fail if too short. -/
def takeBits : Nat → Bits → Option (Bits × Bits)
  | 0, bs => some ([], bs)
  | _ + 1, [] => none
  | n + 1, b :: bs =>
      match takeBits n bs with
      | none => none
      | some (hd, tl) => some (b :: hd, tl)

/-! ## The codec. -/

def encodeFields : Heading → List Nat → Bits
  | [], _ => []
  | _ :: _, [] => []
  | d :: ds, v :: vs => natToBits d.width v ++ encodeFields ds vs

def decodeFields : Heading → Bits → Option (List Nat × Bits)
  | [], bs => some ([], bs)
  | d :: ds, bs =>
      match takeBits d.width bs with
      | none => none
      | some (chunk, rest) =>
          match decodeFields ds rest with
          | none => none
          | some (vs, rest') => some (bitsToNat chunk :: vs, rest')

/-- Pad with zero bits up to the next byte boundary (the single, final alignment). -/
def pad8 (bs : Bits) : Bits :=
  bs ++ List.replicate ((8 - bs.length % 8) % 8) false

/-- Catalog version (`verWidth` bits) once as a prefix, then positional fields, byte-aligned once. -/
def encode (verWidth ver : Nat) (h : Heading) (t : List Nat) : Bits :=
  pad8 (natToBits verWidth ver ++ encodeFields h t)

def decode (verWidth : Nat) (h : Heading) (bs : Bits) : Option (Nat × List Nat) :=
  match takeBits verWidth bs with
  | none => none
  | some (vchunk, rest) =>
      match decodeFields h rest with
      | some (vs, _) => some (bitsToNat vchunk, vs)
      | none => none

/-! ## General structural guarantees. -/

/-- A field occupies exactly its domain's minimum — no per-attribute overhead. -/
theorem natToBits_length (w n : Nat) : (natToBits w n).length = w := by
  induction w generalizing n with
  | zero => rfl
  | succ w ih => simp only [natToBits, List.length_cons, ih]

/-- The payload is exactly `Σ widths` bits for any well-formed tuple: zero metadata, for all headings. -/
theorem encodeFields_length :
    ∀ (h : Heading) (t : List Nat), h.length = t.length →
      (encodeFields h t).length = sumWidths h
  | [], _, _ => rfl
  | d :: ds, [], hlen => by
      rw [List.length_cons, List.length_nil] at hlen; omega
  | d :: ds, v :: vs, hlen => by
      have hlen' : ds.length = vs.length := by
        rw [List.length_cons, List.length_cons] at hlen; omega
      simp only [encodeFields, List.length_append, natToBits_length, sumWidths,
        encodeFields_length ds vs hlen']

/-- Bit-level round trip, for every width: `takeBits` recovers exactly the bits `natToBits` wrote,
    leaving the remainder untouched. This underlies `decode`. -/
theorem takeBits_natToBits (w n : Nat) (rest : Bits) :
    takeBits w (natToBits w n ++ rest) = some (natToBits w n, rest) := by
  induction w generalizing n with
  | zero => rfl
  | succ w ih =>
      show takeBits (w + 1) ((n % 2 == 1) :: (natToBits w (n / 2) ++ rest))
             = some ((n % 2 == 1) :: natToBits w (n / 2), rest)
      simp only [takeBits, ih]

/-! ## Concrete heading: round trip, size bound, and the no-redundancy control.

`hEx` is `(bool, bnat 3, bool)` under a 4-bit catalog version; `tEx = (1, 5, 0)` is a valid tuple. -/

def hEx : Heading := [Dom.bool, Dom.bnat 3, Dom.bool]
def tEx : List Nat := [1, 5, 0]

/-- (1) Round trip: decoding the encoded tuple (version 10) returns exactly the version and row. -/
theorem roundtrip_concrete :
    decode 4 hEx (encode 4 10 hEx tEx) = some (10, tEx) := by decide

/-- Smallest `k` with `n ≤ 2^k`, i.e. ⌈log₂ n⌉ — the information lower bound for `n` symbols. -/
def ceilLog2.go (n : Nat) : Nat → Nat → Nat
  | 0, k => k
  | fuel + 1, k => if n ≤ 2 ^ k then k else ceilLog2.go n fuel (k + 1)

def ceilLog2 (n : Nat) : Nat := ceilLog2.go n n 0

/-- Σ ⌈log₂|Dᵢ|⌉ over the heading — the per-tuple entropy bound for uniform domains. -/
def sumCeil : Heading → Nat
  | [] => 0
  | d :: ds => ceilLog2 d.card + sumCeil ds

/-- Each attribute's width *is* ⌈log₂|domain|⌉, so the minimum is reached per field, not just summed. -/
theorem width_is_ceil_log2 : sumCeil hEx = sumWidths hEx := by decide

/-- The payload carries zero metadata: its length equals `Σ widths` exactly. -/
theorem payload_exact : (encodeFields hEx tEx).length = sumWidths hEx := by decide

/-- (2) Size bound: encoded bits ≤ (Σ ⌈log₂|domain|⌉) + version tag + ≤7 alignment bits. -/
theorem size_bound_concrete :
    (encode 4 10 hEx tEx).length ≤ sumCeil hEx + 4 + 7 := by decide

/-! ### (3) No-redundancy control.

A self-describing encoder that emits a 2-bit type tag before each field is provably larger than
the positional codec and provably exceeds the entropy bound — so any such tag is rejected. -/

def Dom.tag : Dom → Nat
  | .bool => 0
  | .bnat _ => 1

def tagWidth : Nat := 2

def encodeFieldsTagged : Heading → List Nat → Bits
  | [], _ => []
  | _ :: _, [] => []
  | d :: ds, v :: vs =>
      natToBits tagWidth d.tag ++ natToBits d.width v ++ encodeFieldsTagged ds vs

/-- The type-tagged encoder emits strictly more bits than the positional minimal one. -/
theorem tag_is_larger :
    (encodeFields hEx tEx).length < (encodeFieldsTagged hEx tEx).length := by decide

/-- …and strictly exceeds the ⌈log₂⌉ entropy bound, which the positional codec meets. -/
theorem tag_exceeds_entropy :
    sumCeil hEx < (encodeFieldsTagged hEx tEx).length := by decide

end Hidama.ValueCodec
