/-!
# hidama — Hybrid Logical Clock (the two components the commit advances)

Ported from `contract-entity-packet`'s `EntityPacket/Hlc.lean` (MIT). An HLC timestamp is a pair
`(l, c)`: `l` the largest physical time (ms since epoch) this node has seen, `c` a counter ordering
events while `l` stands still. On the wire the pair is one `UInt64` — high 48 bits `l`, low 16 bits
`c` — so comparing the packed integers compares the pairs. In the store the `Clock` relation keeps
the two **as separate attributes** (`hlcMs`, `hlcCounter`), because they are independent facts the
commit advances by different rules.
-/

namespace Hidama

/-- Counter ceiling (16 bits) and physical-time ceiling (48 bits). -/
def Hlc.C_MAX : Nat := 65535
def Hlc.L_MAX : Nat := 281474976710655

/-- A hybrid logical clock: physical ms `l` (< 2^48) and counter `c` (< 2^16). -/
structure Hlc where
  l : Nat
  c : Nat
  deriving Repr, BEq, DecidableEq

/-- Pack to the wire word: `l` in the high 48 bits, `c` in the low 16. -/
def Hlc.pack (h : Hlc) : UInt64 := UInt64.ofNat (h.l * 65536 + h.c)

/-- Unpack the wire word into its two components. -/
def Hlc.unpack (w : UInt64) : Hlc := ⟨w.toNat / 65536, w.toNat % 65536⟩

/-- The order the paper defines: `l` first, then `c`. -/
def Hlc.lt (a b : Hlc) : Bool := a.l < b.l || (a.l == b.l && a.c < b.c)

/-- Advance for a local or send event at physical time `pt`: `l = max l pt`; `c = c+1` if `l`
    stood still, else `0`. Refuses (`none`) rather than overflow the counter. -/
def Hlc.send (h : Hlc) (pt : Nat) : Option Hlc :=
  let l := max h.l pt
  let c := if l == h.l then h.c + 1 else 0
  if l > Hlc.L_MAX || c > Hlc.C_MAX then none else some ⟨l, c⟩

-- The wire word round-trips through the two components (concretely; the golden gate proves the
-- Clock relation round-trips the packet at runtime over all 64 rows).
#guard (Hlc.unpack (Hlc.pack ⟨1780000000000, 42⟩)) == ⟨1780000000000, 42⟩
#guard (Hlc.pack (Hlc.unpack 1180000000000042) == (1180000000000042 : UInt64))
#guard (Hlc.send ⟨100, 5⟩ 100) == some ⟨100, 6⟩
#guard (Hlc.send ⟨100, 5⟩ 200) == some ⟨200, 0⟩

end Hidama
