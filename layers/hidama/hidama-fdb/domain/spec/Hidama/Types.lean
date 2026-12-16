/-!
# hidama — shared canonical types (spec)

The byte-list aliases and the commit outcome, defined once for the whole library so the modules
authored in parallel (`Key`, `Tuple`, `Value`, `Storage`, `Mem`) agree on one definition each.
-/

namespace Hidama

/-- Order-preserving byte encoding of one attribute (a tuple-layer element). -/
abbrev Bytes := List UInt8

/-- A stored key, compared lexicographically as unsigned bytes. -/
abbrev Key := List UInt8

/-- A stored value: an opaque unsigned-byte payload. -/
abbrev Val := List UInt8

/-- The three outcomes of a commit against the live store. -/
inductive CommitResult | ok | conflict | commitUnknown
  deriving DecidableEq, Repr

end Hidama
