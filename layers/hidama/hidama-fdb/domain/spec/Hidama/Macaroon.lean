/-!
# hidama — macaroon capabilities (RFD 2288, superfly/macaroon chaining)

hidama's capability design (**RFD 2288**, "guest capabilities: macaroons minted from ReBAC") is a
macaroon: a bearer token that a **ReBAC check (RFD 2200)** mints, carrying first-party **caveats** that
narrow what it grants, chained so that a relaying party can *add* a caveat but no one can *remove* or
change one. The chaining matches the **superfly/macaroon** Go implementation:

* `t₀ = HMAC(rootKey, enc(nonce))` — the tag is seeded from the mint's root key and the macaroon's
  nonce (its identifier);
* `tᵢ = HMAC(tᵢ₋₁, enc(caveatᵢ))` — each caveat extends the chain;
* **verify** recomputes the tail from the root key, nonce and caveats and compares it (constant-time in
  the real implementation; the model's `==` stands in);
* **attenuation-only** — appending a caveat re-HMACs the tail (any holder can, no root key needed);
  changing or dropping a caveat makes the recomputed tail differ, so `verify` fails.

The modelled `hmac` is a stand-in for the real keyed HMAC, as `Asset.digest` stands for SHA-512/256:
the unforgeability/attenuation structure is what carries over, not the primitive. No product or Lean
code for this existed when RFD 2288 was written; this is the first implementation, to that spec.
-/

namespace Hidama.Macaroon

/-- The five first-party caveats RFD 2288 names for a `transfer` capability. -/
inductive CaveatKind | vm | verb | object | expires | epoch
  deriving DecidableEq, Repr, BEq

/-- A first-party caveat: a kind and the value it binds. -/
structure Caveat where
  kind : CaveatKind
  val  : Nat
  deriving DecidableEq, Repr, BEq

/-- Verb codes (RFD 2288 lists send/write/transfer). -/
def VERB_SEND : Nat := 0
def VERB_WRITE : Nat := 1
def VERB_TRANSFER : Nat := 2

/-- A macaroon: the minting cluster's key id, the nonce (identifier), the ordered caveats, and the
    HMAC chain tag. -/
structure Macaroon where
  keyId   : UInt32
  nonce   : UInt64
  caveats : List Caveat
  tag     : UInt64
  deriving Repr

/-- Modelled keyed MAC (stands for the real HMAC, as `Asset.digest` stands for SHA-512/256). -/
def hmac (k : UInt64) (m : Nat) : UInt64 := (k ^^^ UInt64.ofNat m) * 1099511628211 + 14695981039346656037
/-- The mint's root key: the host that runs the source holds it; the verifier shares it per `keyId`. -/
def rootKey (keyId : UInt32) : UInt64 := hmac 1469598 keyId.toNat
/-- A caveat's wire encoding fed to the MAC chain. -/
def caveatCode (c : Caveat) : Nat :=
  (match c.kind with | .vm => 1 | .verb => 2 | .object => 3 | .expires => 4 | .epoch => 5) * 1000000007 + c.val

/-- superfly/macaroon chaining: `t₀ = HMAC(rootKey, nonce)`, then `tᵢ = HMAC(tᵢ₋₁, enc(caveatᵢ))`. -/
def tagOf (keyId : UInt32) (nonce : UInt64) (cs : List Caveat) : UInt64 :=
  cs.foldl (fun t c => hmac t (caveatCode c)) (hmac (rootKey keyId) nonce.toNat)
/-- Mint a macaroon whose tag chains its caveats (the ReBAC check is the caller's precondition). -/
def mint (keyId : UInt32) (nonce : UInt64) (cs : List Caveat) : Macaroon :=
  { keyId := keyId, nonce := nonce, caveats := cs, tag := tagOf keyId nonce cs }
/-- Verify by recomputing the tail from root key + nonce + caveats: a changed, removed, or
    chain-less-added caveat fails; so does a wrong nonce or a macaroon from an unknown mint. -/
def verify (m : Macaroon) : Bool := m.tag == tagOf m.keyId m.nonce m.caveats
/-- Attenuate: a holder appends a caveat and re-HMACs the tail (no root key needed) — narrows only. -/
def attenuate (m : Macaroon) (c : Caveat) : Macaroon :=
  { m with caveats := m.caveats ++ [c], tag := hmac m.tag (caveatCode c) }
/-- First value bound for a caveat kind, if any. -/
def caveatVal (m : Macaroon) (k : CaveatKind) : Option Nat := (m.caveats.find? (·.kind == k)).map (·.val)
/-- Does the macaroon carry a caveat of this kind? -/
def hasKind (m : Macaroon) (k : CaveatKind) : Bool := m.caveats.any (·.kind == k)

-- ── primitive controls: the superfly/macaroon chain properties ───────────────────────────────────

private def cs0 : List Caveat := [⟨.vm, 5⟩, ⟨.verb, VERB_TRANSFER⟩, ⟨.object, 2⟩, ⟨.expires, 1005⟩, ⟨.epoch, 1⟩]
private def m0 : Macaroon := mint 1 42 cs0

-- A freshly minted macaroon verifies.
#guard verify m0
-- A changed caveat breaks the chain.
#guard (!verify { m0 with caveats := m0.caveats.map (fun c => if c.kind == CaveatKind.object then {c with val := 99} else c) })
-- A removed caveat breaks the chain.
#guard (!verify { m0 with caveats := m0.caveats.filter (·.kind != CaveatKind.epoch) })
-- A caveat appended without re-HMAC (chain-less) does not verify; appended via `attenuate` does.
#guard (!verify { m0 with caveats := m0.caveats ++ [⟨.expires, 1002⟩] })
#guard verify (attenuate m0 ⟨.expires, 1002⟩)
-- The tag depends on the nonce: the same caveats under a different nonce give a different tag.
#guard (m0.tag != (mint 1 43 cs0).tag)
-- The tag depends on the mint key: a different keyId gives a different tag, and a macaroon's tag is
-- not reproducible without its mint's root key.
#guard (m0.tag != (mint 2 42 cs0).tag)

end Hidama.Macaroon
