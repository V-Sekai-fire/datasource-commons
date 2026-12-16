/-
  SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>
  SPDX-License-Identifier: MIT
-/
/-!
# hidama — FDB island-lease (spikes 5025/5027), the machine-checked correctness core

This is the durable, Mathlib-free Lean model of the island-distribution primitive the netphys
scaling plan rests on (`fuzzy-dazzling-penguin-of-906b3fc6`, Stages 2–3). It joins the
witness-DAG proof family (FlowRV, RelEngine, RVWMO, the authority no-double-hold theorem): the
Python spikes `spike/5025-island-lease/` and `spike/5027-warm-standby/` are the **latency**
evidence (renew/transfer/failover ms, p99 — they need a real `fdbserver` and are *not*
reproducible here); this file is the **logic** evidence — the invariants proved as theorems.

Complementary, not duplicative: `spike/5027-warm-standby/lean/WarmStandby.lean` (PR #73) is the
**live-FDB correctness gate** — it drives a real scratch FoundationDB through the repo's
`FdbStorage` C-ABI adapter to *execute* the epoch-fence against serializable commits. This file is
the **proof**: the same fence stated and discharged as pure theorems over an abstract serialized
history, with no adapter plumbing. The gate shows it runs; the proof shows it always holds.

## The one primitive
A lease `("island_lease", island) → (owner, epoch, expiry)` in FDB. `claim` / `renew` /
`transfer` / `commit` / `release` / `takeover` are single **serializable** FDB transactions (FDB's commit *is*
the agreement — no Paxos/Raft of our own). The committed txns therefore form one total order; each
reads the lease as of its own serialization point. We model that order as a `List Op` folded by
`apply`, and the per-txn fence check as the guard inside `apply`. Serializability is thus not an
axiom we add — it is the single-threaded fold itself.

## Islanding
Island membership comes from the resident guest `mjc_world_guest.c`: its `sleepIslandPass` runs a
deterministic union-find over AABB overlap (ascending body index; the representative is the
minimum body index of the component) and publishes the representative in `CubePose.flags >> 8`,
which the host reads to group cubes. There is no separate island-builder. An island is a set of
bodies; the merge is the union of two such sets.

## The epoch-fence (split-brain guard, spike 5027)
The owner carries a monotonic **epoch**. A standby that decides the owner is dead issues a `claim`
that **bumps the epoch in one conditional txn**; every owner write (`commit`, `renew`, `transfer`,
`release`) checks `owner == me ∧ epoch == myEpoch` in the *same* serializable txn. A superseded
owner's writes are therefore CAS-rejected. A claim is refused while another owner's lease is live
(`now < expiry`, the fork's `leaseClaim` policy), so `expiry` governs failover *latency*
(TTL-dominated — the Python finding), never correctness; the fence is the `epoch`, not the `expiry`.
A release hands the island to nobody (owner 0) and bumps the epoch like a transfer, so the epoch
never restarts and the next claim bumps from the released epoch. A `takeover` does not wait for the
expiry: a replica that read the owner's committed tick stop advancing takes the island over in one txn
that requires the owner, epoch and tick it read and bumps the epoch, so it fences the old owner the
way a claim does, while that owner's lease is still live.

## Theorems (all proved, no `sorry`)
1. `at_most_one_writer` — split-brain freedom: no two owners commit at the same epoch, including
   under (a) a false-positive claim against an alive-but-slow owner (`slow_owner_fenced`) and
   (b) a returning SIGKILLed owner (`returning_owner_fenced`). The correctness crux.
   `claim_writes_iff` states the claim policy; `claim_after_release` states that a claim after a
   release bumps past the released epoch. `takeover_writes_iff` states the takeover policy, and
   `takeover_fences_owner` (c) that a takeover fences the old owner whatever its expiry.
2. `merge_step_det` / `step_deterministic` — the merged step is a function of the merged state;
   `merge_bit_identical` is that bit-identity as a concrete Lean equality.
3. `failover_resume` — resuming from durable state yields the same trajectory as the un-killed
   owner (deterministic replay = a pure function of committed state).
-/

namespace Hidama.IslandLease

/-! ## The lease primitive and its durable record -/

/-- `("island_lease", island) → (owner, epoch, expiry)`. `epoch` is the monotonic fence; `expiry`
    is wall-clock ms and matters only to failover latency, never to the invariants below. -/
structure Lease where
  island : Nat
  owner  : Nat
  epoch  : Nat
  expiry : Nat
  deriving Repr, DecidableEq

/-- The per-island durable record: the lease plus the committed state `tick` (the CAS counter in
    `("island_state", island) → (tick, bodies)`). -/
structure Record where
  lease : Lease
  tick  : Nat
  deriving Repr, DecidableEq

/-- The five control-plane transactions. Each is one serializable FDB txn.
    * `claim` — a standby takeover, refused while another owner's lease is live
      (`owner ≠ me ∧ now < expiry`, the fork's `leaseClaim` policy); otherwise it **bumps the
      epoch**. An owner that is alive but slow misses its renewal, so the split-brain proof still
      covers the adversarial case: a *false-positive* claim against a still-alive owner.
    * `renew` — the owner extends its `expiry`; epoch unchanged; fenced.
    * `transfer` — the merge handoff `frm → to` (one node takes both islands); it also bumps the
      epoch, so `frm` is fenced out.
    * `commit` — the gated per-tick write: hold the lease (owner + epoch) AND CAS the tick.
    * `release` — the owner hands the island to nobody (owner 0, expiry 0); fenced; it bumps the
      epoch like a transfer, so the epoch stays monotone across a release.
    * `takeover` — a replica takes the island over from `owner` without waiting for the expiry: it
      requires the stored owner, epoch and tick to be the ones the replica read, and an owner other
      than itself, and **bumps the epoch**; the tick is kept. -/
inductive Op where
  | claim    (me : Nat) (now ttl : Nat)
  | renew    (me epoch now ttl : Nat)
  | transfer (frm to epoch now ttl : Nat)
  | commit   (me epoch prevTick now ttl : Nat)
  | release  (me epoch : Nat)
  | takeover (me owner epoch tick now ttl : Nat)
  deriving Repr, DecidableEq

/-- The serialized effect of one txn on the durable record. The `Bool` is whether the txn *wrote*
    (a writer); a fenced/stale txn leaves the record untouched and returns `false`. -/
def apply (r : Record) : Op → Record × Bool
  | .claim me now ttl =>
      if r.lease.owner ≠ me ∧ now < r.lease.expiry then (r, false)
      else
        ({ lease := { r.lease with owner := me, epoch := r.lease.epoch + 1, expiry := now + ttl },
           tick := r.tick }, true)
  | .renew me e now ttl =>
      if r.lease.owner = me ∧ r.lease.epoch = e then
        ({ r with lease := { r.lease with expiry := now + ttl } }, true)
      else (r, false)
  | .transfer frm dst e now ttl =>
      if r.lease.owner = frm ∧ r.lease.epoch = e then
        ({ r with lease := { r.lease with owner := dst, epoch := r.lease.epoch + 1, expiry := now + ttl } }, true)
      else (r, false)
  | .commit me e prevTick now ttl =>
      if r.lease.owner = me ∧ r.lease.epoch = e ∧ r.tick = prevTick then
        ({ lease := { r.lease with expiry := now + ttl }, tick := r.tick + 1 }, true)
      else (r, false)
  | .release me e =>
      if r.lease.owner = me ∧ r.lease.epoch = e then
        ({ r with lease := { r.lease with owner := 0, epoch := r.lease.epoch + 1, expiry := 0 } }, true)
      else (r, false)
  | .takeover me o e t now ttl =>
      if r.lease.owner = o ∧ r.lease.epoch = e ∧ r.tick = t ∧ o ≠ me then
        ({ lease := { r.lease with owner := me, epoch := r.lease.epoch + 1, expiry := now + ttl },
           tick := r.tick }, true)
      else (r, false)

/-- The record after a txn. -/
def applyOp (r : Record) (op : Op) : Record := (apply r op).1

/-- Whether a txn wrote (committed as a writer). -/
def writes (r : Record) (op : Op) : Bool := (apply r op).2

/-- The durable record after a serialized sequence of txns — the FDB commit order itself. -/
def run (r : Record) (ops : List Op) : Record := ops.foldl applyOp r

@[simp] theorem run_nil (r : Record) : run r [] = r := rfl
@[simp] theorem run_cons (r : Record) (op : Op) (ops : List Op) :
    run r (op :: ops) = run (applyOp r op) ops := rfl

/-! ## Fence lemmas -/

/-- One txn never lowers the epoch. -/
theorem epoch_mono_step (r : Record) (op : Op) :
    r.lease.epoch ≤ (applyOp r op).lease.epoch := by
  cases op <;> simp only [applyOp, apply]
  · split <;> simp_all                    -- claim: refused (unchanged) or epoch + 1
  · split <;> simp_all                    -- renew: epoch unchanged
  · split <;> simp_all                    -- transfer: epoch + 1 (success) or unchanged
  · split <;> simp_all                    -- commit: epoch unchanged
  · split <;> simp_all                    -- release: epoch + 1 (success) or unchanged
  · split <;> simp_all                    -- takeover: epoch + 1 (success) or unchanged

/-- A serialized sequence never lowers the epoch. -/
theorem epoch_mono (r : Record) (ops : List Op) :
    r.lease.epoch ≤ (run r ops).lease.epoch := by
  induction ops generalizing r with
  | nil => simp
  | cons op rest ih =>
    rw [run_cons]
    exact Nat.le_trans (epoch_mono_step r op) (ih (applyOp r op))

/-- If one txn leaves the epoch fixed, it leaves the owner fixed too. A `claim`/`transfer`/`release`
    would strictly raise the epoch, so an unchanged epoch means no ownership change happened. -/
theorem step_epoch_fixes_owner (r : Record) (op : Op)
    (h : (applyOp r op).lease.epoch = r.lease.epoch) :
    (applyOp r op).lease.owner = r.lease.owner := by
  cases op <;> simp only [applyOp, apply] at h ⊢
  · split <;> simp_all <;> omega -- claim: a refusal keeps the owner; an admit bumps (contra h)
  · split <;> simp_all           -- renew: owner unchanged
  · split <;> simp_all <;> omega -- transfer: success bumps epoch (contra h); failure keeps owner
  · split <;> simp_all           -- commit: owner unchanged
  · split <;> simp_all <;> omega -- release: success bumps epoch (contra h); failure keeps owner
  · split <;> simp_all <;> omega -- takeover: success bumps epoch (contra h); failure keeps owner

/-- If a whole sequence leaves the epoch fixed, it leaves the owner fixed too. -/
theorem run_epoch_fixes_owner (r : Record) (ops : List Op)
    (h : (run r ops).lease.epoch = r.lease.epoch) :
    (run r ops).lease.owner = r.lease.owner := by
  induction ops generalizing r with
  | nil => simp
  | cons op rest ih =>
    rw [run_cons] at h ⊢
    have hstep : r.lease.epoch ≤ (applyOp r op).lease.epoch := epoch_mono_step r op
    have htail : (applyOp r op).lease.epoch ≤ (run (applyOp r op) rest).lease.epoch :=
      epoch_mono (applyOp r op) rest
    -- epoch is pinned at both ends, so every step in between preserved it
    have hmid : (applyOp r op).lease.epoch = r.lease.epoch := by omega
    have htaileq : (run (applyOp r op) rest).lease.epoch = (applyOp r op).lease.epoch := by omega
    rw [ih (applyOp r op) htaileq, step_epoch_fixes_owner r op hmid]

/-- A successful commit requires that *this* caller owns the *current* epoch. -/
theorem commit_writes_iff (r : Record) (me e prevTick now ttl : Nat) :
    writes r (.commit me e prevTick now ttl) = true ↔
      r.lease.owner = me ∧ r.lease.epoch = e ∧ r.tick = prevTick := by
  simp only [writes, apply]
  split <;> simp_all

/-- A successful commit does not move the lease's owner or epoch (only expiry/tick advance). -/
theorem commit_success_fixes_lease (r : Record) (me e prevTick now ttl : Nat)
    (h : writes r (.commit me e prevTick now ttl) = true) :
    (applyOp r (.commit me e prevTick now ttl)).lease.owner = r.lease.owner ∧
    (applyOp r (.commit me e prevTick now ttl)).lease.epoch = r.lease.epoch := by
  simp only [writes, apply] at h
  simp only [applyOp, apply]
  split <;> simp_all

/-- **The fence.** A commit whose claimed epoch is not the record's current epoch writes nothing.
    This is the one line that stops split brain. -/
theorem stale_epoch_rejected (r : Record) (me e prevTick now ttl : Nat)
    (h : r.lease.epoch ≠ e) :
    writes r (.commit me e prevTick now ttl) = false := by
  simp only [writes, apply]
  split <;> simp_all

/-! ## Theorem 1 — at-most-one-writer / split-brain freedom -/

/-- **Split-brain freedom (the correctness crux).** Take any serialized history: a first commit by
    `me1` at epoch `e`, then any further txns `mid`, then a second commit by `me2` *at the same
    epoch* `e`. Both cannot be distinct owners — `me1 = me2`. The epoch-fence (monotone epoch, and a
    commit requires the current epoch) forces it: the epoch is pinned to `e` at both commits, so no
    claim/transfer intervened, so the owner never moved. -/
theorem at_most_one_writer
    (r0 : Record) (pre mid : List Op)
    (me1 e p1 n1 l1 me2 p2 n2 l2 : Nat)
    (h1 : writes (run r0 pre) (.commit me1 e p1 n1 l1) = true)
    (h2 : writes (run (applyOp (run r0 pre) (.commit me1 e p1 n1 l1)) mid)
                 (.commit me2 e p2 n2 l2) = true) :
    me1 = me2 := by
  -- S0 = the record the first commit sees; S1 = after it; S2 = the record the second commit sees.
  -- first commit: S0 is owned by me1 at epoch e
  have hc1 := (commit_writes_iff (run r0 pre) me1 e p1 n1 l1).1 h1
  -- the first commit keeps owner/epoch; S1 is still owned by me1 at epoch e
  have hfix := commit_success_fixes_lease (run r0 pre) me1 e p1 n1 l1 h1
  have ho1 : (applyOp (run r0 pre) (.commit me1 e p1 n1 l1)).lease.owner = me1 := by
    rw [hfix.1, hc1.1]
  have he1 : (applyOp (run r0 pre) (.commit me1 e p1 n1 l1)).lease.epoch = e := by
    rw [hfix.2, hc1.2.1]
  -- second commit: S2 is owned by me2 at epoch e
  have hc2 := (commit_writes_iff
      (run (applyOp (run r0 pre) (.commit me1 e p1 n1 l1)) mid) me2 e p2 n2 l2).1 h2
  -- epoch pinned at e across `mid` ⇒ owner unchanged ⇒ me2 = me1
  have hpin : (run (applyOp (run r0 pre) (.commit me1 e p1 n1 l1)) mid).lease.epoch
             = (applyOp (run r0 pre) (.commit me1 e p1 n1 l1)).lease.epoch := by
    rw [hc2.2.1, he1]
  have howner := run_epoch_fixes_owner (applyOp (run r0 pre) (.commit me1 e p1 n1 l1)) mid hpin
  rw [hc2.1, ho1] at howner
  exact howner.symm

/-- **The claim policy.** A claim writes iff no other owner holds a live lease. -/
theorem claim_writes_iff (r : Record) (me now ttl : Nat) :
    writes r (.claim me now ttl) = true ↔ ¬ (r.lease.owner ≠ me ∧ now < r.lease.expiry) := by
  simp only [writes, apply]
  split <;> simp_all

/-- **A release never restarts the epoch.** After a successful release any claim is admitted, and
    it lands two epochs above the released owner's, past every epoch that owner wrote under. -/
theorem claim_after_release (r : Record) (me e s now ttl : Nat)
    (h : writes r (.release me e) = true) :
    writes (applyOp r (.release me e)) (.claim s now ttl) = true ∧
    (applyOp (applyOp r (.release me e)) (.claim s now ttl)).lease.epoch = r.lease.epoch + 2 := by
  simp only [writes, apply] at h
  simp only [writes, applyOp, apply]
  split at h <;> simp_all

/-- **The takeover policy.** A takeover writes iff the stored owner, epoch and tick are the ones the
    replica read and the owner is not the replica; the expiry plays no part. -/
theorem takeover_writes_iff (r : Record) (me o e t now ttl : Nat) :
    writes r (.takeover me o e t now ttl) = true ↔
      r.lease.owner = o ∧ r.lease.epoch = e ∧ r.tick = t ∧ o ≠ me := by
  simp only [writes, apply]
  split <;> simp_all

/-- **(c) a takeover before the TTL.** A replica takes the island over from owner `o` at epoch `e`,
    whatever `o`'s expiry; `o`'s next commit under `e` is fenced: it writes nothing. -/
theorem takeover_fences_owner (r : Record) (me o e t now ttl p now2 ttl2 : Nat)
    (h : writes r (.takeover me o e t now ttl) = true) :
    writes (applyOp r (.takeover me o e t now ttl)) (.commit o e p now2 ttl2) = false := by
  have hguard := (takeover_writes_iff r me o e t now ttl).1 h
  apply stale_epoch_rejected
  simp only [applyOp, apply]
  split
  · dsimp only; omega   -- the takeover wrote epoch e + 1
  · contradiction       -- the guard held

/-- **(a) false-positive claim against an alive-but-slow owner.** Owner `o` is merely slow and
    missed its renewal, so its lease has expired; a standby `s` claims (bumping the epoch). When
    `o`'s commit — still naming the old epoch — is serialized after the claim, it is fenced: it
    writes nothing. -/
theorem slow_owner_fenced (r : Record) (o s p now ttl now2 ttl2 : Nat)
    (hadmit : r.lease.owner = s ∨ r.lease.expiry ≤ now) :
    writes (applyOp r (.claim s now ttl)) (.commit o r.lease.epoch p now2 ttl2) = false := by
  apply stale_epoch_rejected
  simp only [applyOp, apply]
  split
  · rename_i hlive
    rcases hadmit with howner | hexpired
    · exact absurd howner hlive.1
    · exact absurd hlive.2 (Nat.not_lt.mpr hexpired)
  · simp

/-- **(b) a returning SIGKILLed owner.** After the owner was killed, any sequence that raised the
    epoch above the owner's last-held `oEpoch` fences the owner's late commit when it returns. -/
theorem returning_owner_fenced (r : Record) (ops : List Op) (o oEpoch p now ttl : Nat)
    (h : oEpoch < (run r ops).lease.epoch) :
    writes (run r ops) (.commit o oEpoch p now ttl) = false := by
  apply stale_epoch_rejected
  omega

/-! ## Executable checks of the lease state machine (`#guard`, native eval) -/

private def r0 : Record := { lease := { island := 0, owner := 7, epoch := 1, expiry := 1000 }, tick := 0 }

-- a claim against a live owner is refused; the owner's own re-claim is admitted
#guard writes r0 (.claim 9 500 1000) == false
#guard writes r0 (.claim 7 500 1000) == true
-- once the lease has expired, a claim bumps the epoch and installs the new owner
#guard (applyOp r0 (.claim 9 1000 1000)).lease.epoch == 2
#guard (applyOp r0 (.claim 9 1000 1000)).lease.owner == 9
-- renew by a non-owner is rejected; by the owner it is accepted
#guard writes r0 (.renew 8 1 0 1000) == false
#guard writes r0 (.renew 7 1 0 1000) == true
-- the per-tick commit CASes the tick: right prevTick commits, stale prevTick is rejected
#guard writes r0 (.commit 7 1 0 0 1000) == true
#guard writes r0 (.commit 7 1 5 0 1000) == false
-- transfer hands the island to a new owner and fences the old one out (epoch bumped)
#guard (applyOp r0 (.transfer 7 9 1 0 1000)).lease.owner == 9
#guard (applyOp r0 (.transfer 7 9 1 0 1000)).lease.epoch == 2
-- release is fenced, hands the island to nobody, and the next claim bumps past the released epoch
#guard writes r0 (.release 8 1) == false
#guard (applyOp r0 (.release 7 1)).lease.owner == 0
#guard (applyOp (applyOp r0 (.release 7 1)) (.claim 9 0 1000)).lease.epoch == 3
-- a takeover needs the owner, epoch and tick the replica read, not an expired lease: at now 500, with
-- 7's lease live to 1000, it is admitted and bumps the epoch; once the tick moved it is refused; and
-- no node takes an island over from itself
#guard writes r0 (.takeover 9 7 1 0 500 1000) == true
#guard (applyOp r0 (.takeover 9 7 1 0 500 1000)).lease.epoch == 2
#guard writes r0 (.takeover 9 7 1 1 500 1000) == false
#guard writes r0 (.takeover 7 7 1 0 500 1000) == false
-- split-brain scenario end to end: owner 7 commits, standby 9 claims after 7's lease expired
-- (false positive: 7 is slow, not dead), owner 7's stale-epoch commit is rejected, new owner 9
-- commits at the new epoch.
#guard
  let s1 := applyOp r0 (.commit 7 1 0 0 1000)          -- 7 commits tick 0→1 at epoch 1
  let s2 := applyOp s1 (.claim 9 1000 1000)            -- 9 claims → epoch 2
  (writes s2 (.commit 7 1 1 0 1000) == false) &&       -- 7 is fenced (still thinks epoch 1)
  (writes s2 (.commit 9 2 1 0 1000) == true)           -- 9 commits at epoch 2
-- the same with a takeover before the TTL: 9 takes over at now 500 while 7's lease runs to 1000
#guard
  let s1 := applyOp r0 (.commit 7 1 0 0 1000)          -- 7 commits tick 0→1 at epoch 1
  let s2 := applyOp s1 (.takeover 9 7 1 1 500 1000)    -- 9 read (7, 1, tick 1) unchanged → epoch 2
  (writes s2 (.commit 7 1 1 0 1000) == false) &&       -- 7 is fenced
  (writes s2 (.commit 9 2 1 0 1000) == true)           -- 9 commits at epoch 2

/-! ## The abstract deterministic sim (bodies, islands, merge, step)

Fixed-point integers (no `Float`), so "bit-identical" is exact Lean equality. Each body is
`(pos, vel)`; a world is an id-keyed list of bodies; island membership is a set of ids (the
guest's union-find over AABB overlap, `sleepIslandPass`, the minimum body index in
`CubePose.flags >> 8`). The merge of two islands is the union; the owner of the merged island
steps the union in a canonical (id-sorted) order — exactly why replay and merge are deterministic.
-/

abbrev Body := Int × Int           -- (pos, vel)
abbrev KWorld := List (Nat × Body) -- id-keyed bodies

def gravity : Int := -1

/-- One body's local update: gravity, then a floor bounce at 0. Purely local — no neighbours. -/
def integrate (b : Body) : Body :=
  let v := b.2 + gravity
  let p := b.1 + v
  if p < 0 then (0, -v) else (p, v)

/-- Sorted insert by id (stable canonical order; a duplicate id is replaced). -/
def insID : KWorld → (Nat × Body) → KWorld
  | [], kb => [kb]
  | (i, b) :: rest, kb =>
    if kb.1 < i then kb :: (i, b) :: rest
    else if kb.1 = i then kb :: rest
    else (i, b) :: insID rest kb

/-- Canonicalize a world into id-sorted order (insertion sort) — the owner's deterministic order. -/
def canon (w : KWorld) : KWorld := w.foldl insID []

/-- Two bodies are in contact when their positions are within one unit. -/
def close (a b : Body) : Bool := (a.1 - b.1).natAbs ≤ 1

/-- A deterministic left-to-right coupling pass (structural on the tail): a body in contact with
    its right neighbour adopts that neighbour's velocity — the island's contact resolution, applied
    in the canonical id order. -/
def couple : KWorld → KWorld
  | [] => []
  | (i, bi) :: tail =>
    match tail with
    | [] => [(i, bi)]
    | (_, bj) :: _ =>
      let bi' : Body := if close bi bj then (bi.1, bj.2) else bi
      (i, bi') :: couple tail

/-- One deterministic tick over a canonicalized world: integrate every body, then couple. -/
def stepRaw (w : KWorld) : KWorld := couple (w.map (fun kb => (kb.1, integrate kb.2)))

/-- The island step as the owner runs it: canonicalize, then tick. A pure function of the world. -/
def stepW (w : KWorld) : KWorld := stepRaw (canon w)

/-- The merge of two islands is their union of bodies (the merged owner holds both). -/
def mergeW (a b : KWorld) : KWorld := a ++ b

/-- `n` deterministic ticks. -/
def stepN : Nat → KWorld → KWorld
  | 0, w => w
  | n + 1, w => stepN n (stepW w)

/-- A deterministic digest for equality — mirrors the Python's SHA-256 state hash (not
    cryptographic; equality of digests follows from equality of worlds). -/
def digestW (w : KWorld) : Int := (canon w).foldl (fun h kb => h * 1000003 + kb.2.1 * 131 + kb.2.2) 0

/-! ## Theorem 2 — merge determinism -/

/-- The merged step is a *function* of the merged state: identical merged states step identically
    (deterministic replay, the root of all three results). -/
theorem step_deterministic {w w' : KWorld} (h : w = w') : stepW w = stepW w' := by rw [h]

/-- **Bit-identical merge (a concrete Lean equality).** Two islands A (ids 0,1) and B (ids 2,3):
    stepping the union is independent of merge direction (A∪B vs B∪A) because the owner
    canonicalizes before stepping. This is the merge determinism the spike measured as a SHA
    match, here as an exact kernel-checked equality. -/
theorem merge_bit_identical :
    stepW (mergeW [(0, (5, 0)), (1, (3, 0))] [(2, (0, 0)), (3, (0, 0))])
      = stepW (mergeW [(2, (0, 0)), (3, (0, 0))] [(0, (5, 0)), (1, (3, 0))]) := by
  decide

/-- The merged step is the same whichever island was transferred into the other. -/
theorem merge_step_det (a b : KWorld) (h : canon (mergeW a b) = canon (mergeW b a)) :
    stepW (mergeW a b) = stepW (mergeW b a) := by
  simp only [stepW, h]

/-! ## Theorem 3 — deterministic failover resume -/

/-- Iterating the step composes: `a + b` ticks = `b` ticks after `a` ticks. The algebra behind
    "resume from the durable tick = keep going". -/
theorem stepN_add (a b : Nat) (w : KWorld) :
    stepN (a + b) w = stepN b (stepN a w) := by
  induction a generalizing w with
  | zero => simp [stepN]
  | succ n ih =>
    show stepN (n + 1 + b) w = stepN b (stepN (n + 1) w)
    have : n + 1 + b = (n + b) + 1 := by omega
    rw [this]
    simp only [stepN]
    rw [ih (stepW w)]

/-- **Deterministic failover resume.** Kill the owner at tick `killAt` (`≤ target`); the survivor
    reads the FDB-durable state `stepN killAt w0` and resumes. Its trajectory to `target` is
    bit-identical to the un-killed owner's — resume is a pure function of the committed state. -/
theorem failover_resume (w0 : KWorld) (killAt target : Nat) (h : killAt ≤ target) :
    stepN (target - killAt) (stepN killAt w0) = stepN target w0 := by
  rw [← stepN_add killAt (target - killAt) w0]
  congr 1
  omega

/-- The digest the survivor commits equals the un-killed baseline digest (the spike's SHA match). -/
theorem failover_digest_identical (w0 : KWorld) (killAt target : Nat) (h : killAt ≤ target) :
    digestW (stepN (target - killAt) (stepN killAt w0)) = digestW (stepN target w0) := by
  rw [failover_resume w0 killAt target h]

/-! ## Executable checks of the sim / merge / failover -/

private def worldA : KWorld := [(0, (5, 0)), (1, (3, 0))]
private def worldB : KWorld := [(2, (0, 0)), (3, (0, 0))]

-- the merged step is order-independent (merge determinism), natively evaluated
#guard stepW (mergeW worldA worldB) == stepW (mergeW worldB worldA)
#guard digestW (mergeW worldA worldB) == digestW (mergeW worldB worldA)
-- failover: resume from tick 7 equals the un-killed run to tick 12 (over the merged world)
#guard stepN (12 - 7) (stepN 7 (mergeW worldA worldB)) == stepN 12 (mergeW worldA worldB)
#guard digestW (stepN 5 (stepN 7 (mergeW worldA worldB))) == digestW (stepN 12 (mergeW worldA worldB))

-- End-to-end: owner O steps a durable island, is killed at tick k, survivor S claims (epoch bump)
-- and resumes from the durable state; the resumed digest equals the un-killed baseline. This ties
-- the lease fence (Record/Op) to the deterministic sim (stepN) exactly as spike 5027 does.
#guard
  let w0 := mergeW worldA worldB
  let target := 10
  let k := 6
  -- lease side: O claims, S later claims (epoch bump), O's stale-epoch commit is fenced
  let lo := applyOp r0 (.claim 1 1000 1000)         -- O = owner 1, epoch 2
  let ls := applyOp lo (.claim 2 2000 1000)         -- S = owner 2, epoch 3 (O's lease expired)
  let oFenced := writes ls (.commit 1 2 0 0 1000) == false   -- returning O fenced
  -- sim side: durable state at kill = stepN k w0; survivor resumes to target
  let resumed := stepN (target - k) (stepN k w0)
  let baseline := stepN target w0
  oFenced && (digestW resumed == digestW baseline) && (resumed == baseline)

end Hidama.IslandLease
