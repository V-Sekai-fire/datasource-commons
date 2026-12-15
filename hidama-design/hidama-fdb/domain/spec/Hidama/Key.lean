import Hidama.Types
/-!
# hidama — M0 key / encoding model (spec)

The ETNF→FDB mapping and the native record encoding at the level M0 needs: round-trip, encode
injectivity, and no-NULL (absence is a missing tuple, never a sentinel). Expanded in later
milestones; CI's `spec` job builds this.

Superseded by `Hidama/RelationalStore.lean`, the relational store v1, where a value is a tuple that
starts with its catalog version. No spec builds on this model; step 3b removes it with the old layouts.
-/

namespace Hidama.Record

/-- A stored record value: the catalog version it was written under, then attribute payloads
    positionally — zero metadata within a version (no field names/tags/count). -/
structure Encoded where
  catalogVersion : Nat
  payload : List Bytes
  deriving DecidableEq, Repr

def encode (ver : Nat) (attrs : List Bytes) : Encoded :=
  { catalogVersion := ver, payload := attrs }

def decode (e : Encoded) : Nat × List Bytes := (e.catalogVersion, e.payload)

/-- Round trip: decoding recovers the catalog version and attribute payloads. -/
theorem decode_encode (ver : Nat) (attrs : List Bytes) :
    decode (encode ver attrs) = (ver, attrs) := rfl

/-- Encode is injective: no two distinct `(version, attrs)` share an encoding. -/
theorem encode_injective {v₁ v₂ : Nat} {a₁ a₂ : List Bytes}
    (h : encode v₁ a₁ = encode v₂ a₂) : v₁ = v₂ ∧ a₁ = a₂ := by
  simp only [encode, Encoded.mk.injEq] at h
  exact h

/-! ## No NULLs: absence is a missing tuple, never a sentinel.

An optional attribute lives in its own satellite relation, modeled as an association list keyed
by the entity key. "Missing" = the key is absent; there is no NULL value in the record. -/

abbrev EntityKey := Nat

abbrev Satellite (α : Type) := List (EntityKey × α)

def lookup {α : Type} (s : Satellite α) (k : EntityKey) : Option α :=
  (s.find? (·.1 == k)).map (·.2)

/-- Absence is `none`, not a sentinel stored inside the record. -/
theorem absent_is_none {α : Type} (k : EntityKey) :
    lookup ([] : Satellite α) k = none := rfl

/-- Rule-2 control: a present value is distinct from absence — missing data is modeled by
    omission, never by a stored sentinel. -/
example : lookup [(7, (0 : UInt8))] 7 ≠ (none : Option UInt8) := by decide

end Hidama.Record
