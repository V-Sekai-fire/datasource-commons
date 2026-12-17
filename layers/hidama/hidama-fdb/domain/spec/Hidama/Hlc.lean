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

/-- Advance for a **receive / takeover** at physical time `pt`, merging this clock `h` with a clock
    `m` learned from elsewhere — a packet, a departed lease holder, or another cluster — so every
    later event strictly dominates both. `l = max h.l m.l pt`; the counter steps past whichever
    components tie the winning `l` (both, this one, or the other), and is `0` when `pt` alone set it.
    Refuses (`none`) rather than overflow the counter. This is the generalisation of `Hlc.send`:
    `recv h h pt = send h pt`, since a send is a receive of one's own clock. The write path advances
    an entity's own stored clock with `send`; a cross-holder takeover or a cross-cluster crossing,
    which ingests a clock it did not itself stamp, advances with `recv`. -/
def Hlc.recv (h m : Hlc) (pt : Nat) : Option Hlc :=
  let l := max (max h.l m.l) pt
  let c :=
    if l == h.l && l == m.l then max h.c m.c + 1
    else if l == h.l then h.c + 1
    else if l == m.l then m.c + 1
    else 0
  if l > Hlc.L_MAX || c > Hlc.C_MAX then none else some ⟨l, c⟩

-- The wire word round-trips through the two components (concretely; the golden gate proves the
-- Clock relation round-trips the packet at runtime over all 64 rows).
#guard (Hlc.unpack (Hlc.pack ⟨1780000000000, 42⟩)) == ⟨1780000000000, 42⟩
#guard (Hlc.pack (Hlc.unpack 1180000000000042) == (1180000000000042 : UInt64))
#guard (Hlc.send ⟨100, 5⟩ 100) == some ⟨100, 6⟩
#guard (Hlc.send ⟨100, 5⟩ 200) == some ⟨200, 0⟩

-- `recv` generalises `send` (a receive of one's own clock), and merges two clocks so the result
-- strictly dominates both — the takeover-monotone property a new holder or a border crossing needs.
#guard (Hlc.recv ⟨100, 5⟩ ⟨100, 5⟩ 100) == Hlc.send ⟨100, 5⟩ 100          -- = some ⟨100, 6⟩
#guard (Hlc.recv ⟨100, 5⟩ ⟨100, 7⟩ 100) == some ⟨100, 8⟩                   -- tie on l: the larger counter, +1
#guard (Hlc.recv ⟨100, 5⟩ ⟨90, 3⟩ 100) == some ⟨100, 6⟩                    -- local l wins: local counter +1
#guard (Hlc.recv ⟨90, 5⟩ ⟨100, 3⟩ 95) == some ⟨100, 4⟩                     -- remote l wins: remote counter +1
#guard (Hlc.recv ⟨90, 5⟩ ⟨95, 3⟩ 100) == some ⟨100, 0⟩                     -- physical time wins: fresh counter
#guard (match Hlc.recv ⟨100, 5⟩ ⟨100, 7⟩ 100 with
        | some r => Hlc.lt ⟨100, 5⟩ r && Hlc.lt ⟨100, 7⟩ r
        | none => false)

end Hidama
