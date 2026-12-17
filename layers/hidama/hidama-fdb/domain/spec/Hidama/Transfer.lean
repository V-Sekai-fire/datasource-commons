import Hidama.Storage
import Hidama.Tuple
import Hidama.EntityPacket
import Hidama.EntityEtnf
import Hidama.EntityOps
import Hidama.Hlc
import Hidama.Macaroon
/-!
# hidama — cross-cluster entity transfer: the border crossing as a macaroon (spike 5014)

`Zone.handoverTxn` moves an entity between zones of **one** FoundationDB cluster as a single
strict-serializable commit — fork-free for free, at 64 Hz, on the hot path. That only works inside a
cluster; one commit cannot span two independent commit systems. Live, synchronous multi-DC operation
of the authoritative store (a per-tick cross-cluster commit) stays a non-goal: the WAN RTT would blow
the frame budget and widen the OCC conflict window ~40×.

A region crossing is not the hot path — it is a **border crossing**: rare, explicit, latency-tolerant
(the entity is "at customs" for ~1 WAN RTT). We do it with a fenced baton-pass, and the baton is a
**macaroon** (`Hidama.Macaroon`), exactly hidama's capability design: **RFD 2288 (guest capabilities:
macaroons minted from ReBAC)** defines a `transfer` capability — "the guest's VM moves to the object
zone" — as a macaroon with caveats `[vm, verb, object, expires, epoch]`, minted only after a **ReBAC
check (RFD 2200)** and carried between zones, where *"a zone that hands work to another zone adds
caveats before it passes the macaroon on … nobody can remove a caveat, because the HMAC chain then
fails."* The chaining follows **superfly/macaroon** (see `Hidama.Macaroon`).

1. **Exit stamp** (`exitTxn`, a serializable commit in the **source** cluster) — the ReBAC check is
   `owner == writer`; on success it clears the entity, bumps a per-gid monotonic transfer-epoch, and
   **mints the `transfer` macaroon** (nonce derived from `gid`+`epoch`) with caveats `vm = gid`,
   `verb = transfer`, `object = toZone`, `expires = now + TTL`, `epoch`. The `Passport` carries that
   macaroon plus the entity's state (the VM memory the crossing moves).
2. **In transit** — the `Passport` crosses the WAN; it is the sole source of truth.
3. **Entry stamp** (`entryTxn`, a serializable commit in the **destination** cluster) — verify the
   macaroon's HMAC chain, require the mandatory caveats, and admit iff **every** caveat holds here:
   the object is this zone, it has not expired, and the epoch strictly exceeds this cluster's fence.

**Fork-free by construction.** The entity's live state is in exactly one jurisdiction at all times —
source (before exit), the passport in transit, or destination (after entry). The monotonic epoch is
now an **epoch caveat** but still gates admission (replay/stale ⇒ fenced); a departed entity cannot be
re-exited (its relations are gone); a crash mid-transfer parks it in the passport (recoverable, never
duplicated). A tampered or truncated macaroon fails the chain (`forged`); an attenuating caveat added
by a relaying zone narrows the grant and is enforced. This is fz's `STAGING → INCOMING → ACK`
re-expanded across clusters, where `handoverTxn` collapsed it within one — one commit at home, a
macaroon-carried transfer at the seam.
-/

namespace Hidama.Transfer

open Hidama.Storage (Store)
open Hidama.EntityEtnf (Rel key beBytes beToNat Ent read u32le)
open Hidama.EntityPacket (Class)
open Hidama.Macaroon (Caveat CaveatKind Macaroon VERB_TRANSFER mint verify attenuate caveatVal hasKind)

/-- A transfer macaroon's validity window (RFD 2288: "an expiry at most 5 s away"). -/
def TTL : Nat := 5

/-- The admit context a caveat is checked against at entry. -/
structure Ctx where
  gid   : UInt32
  zone  : UInt32
  clock : Nat
  fence : Nat

/-- Does a single caveat hold in this admit context? (`epoch` is the monotonic fence; `expires` the
    TTL; `object` the destination; `vm` the entity; `verb` the transfer verb.) -/
def holdsCaveat (ctx : Ctx) (c : Caveat) : Bool :=
  match c.kind with
  | .vm      => c.val == ctx.gid.toNat
  | .verb    => c.val == VERB_TRANSFER
  | .object  => c.val == ctx.zone.toNat
  | .expires => ctx.clock ≤ c.val
  | .epoch   => ctx.fence < c.val

/-- Per-gid monotonic transfer-epoch fence key (its own one-byte subspace, tag 20). -/
def fenceKey (gid : UInt32) : Key := TupleCodec.encode [[(20 : UInt8)], beBytes 4 gid.toNat]
/-- The highest transfer-epoch this cluster has committed for `gid` (0 if never). -/
def fenceOf (s : Store) (gid : UInt32) : Nat :=
  match Store.get s (fenceKey gid) with | some v => beToNat v | none => 0
/-- Is entity `gid` live (present) at `(zone, gid)` in this cluster? -/
def liveAt (s : Store) (zone gid : UInt32) : Bool := (read s zone gid).isSome

/-- Clear every relation + the positional index for `(zone, gid)` (the entity leaves this cluster). -/
def clearEnt (s : Store) (zone gid : UInt32) (code : Nat) : Store :=
  let s := Store.clear s (key .entity zone gid)
  let s := Store.clear s (key .owner zone gid)
  let s := Store.clear s (key .transform zone gid)
  let s := Store.clear s (key .motion zone gid)
  let s := Store.clear s (key .clock zone gid)
  let s := Store.clear s (key .subIndex zone gid)
  let s := Store.clear s (key .payload zone gid)
  Store.clear s (EntityOps.posIndexKey zone code gid.toNat)

/-- The durable in-transit record: the `transfer` macaroon + the entity state it moves. -/
structure Passport where
  cap : Macaroon
  ent : Ent

inductive ExitOutcome
  | exited (src' : Store) (p : Passport)  -- committed: gid cleared, fence bumped, macaroon minted
  | denied                                -- entity absent, or the ReBAC check (owner) fails

inductive EntryOutcome
  | entered (dst' : Store)  -- committed: gid admitted, fence raised to the epoch caveat
  | forged                  -- the macaroon's HMAC chain is invalid or a mandatory caveat is missing
  | fenced                  -- chain valid but a caveat fails here (wrong zone, expired, stale epoch)

/-- **Exit stamp** — source cluster: ReBAC-check (owner), clear the entity, bump the epoch, and mint
    the `transfer` macaroon with caveats `vm/verb/object/expires/epoch` (RFD 2288). -/
def exitTxn (src : Store) (zone gid writer toZone keyId : UInt32) (clock : Nat) : ExitOutcome :=
  match read src zone gid with
  | none => .denied
  | some e =>
    if e.owner != writer then .denied
    else
      let epoch := fenceOf src gid + 1
      let nonce : UInt64 := UInt64.ofNat (gid.toNat * 1048576 + epoch)
      let cs : List Caveat :=
        [⟨.vm, gid.toNat⟩, ⟨.verb, VERB_TRANSFER⟩, ⟨.object, toZone.toNat⟩,
         ⟨.expires, clock + TTL⟩, ⟨.epoch, epoch⟩]
      let s1 := clearEnt src zone gid (EntityOps.codeOfPos e.posUm)
      let s2 := Store.set s1 (fenceKey gid) (beBytes 8 epoch)
      .exited s2 { cap := mint keyId nonce cs, ent := e }

/-- **Entry stamp** — destination cluster: verify the HMAC chain, require the mandatory caveats, and
    admit iff every caveat holds here (object = this zone, not expired, epoch strictly above fence). -/
def entryTxn (dst : Store) (p : Passport) (thisZone : UInt32) (clock : Nat) : EntryOutcome :=
  let m := p.cap
  if !verify m then .forged
  else if !([CaveatKind.vm, .verb, .object, .expires, .epoch].all (hasKind m)) then .forged
  else match caveatVal m .vm, caveatVal m .epoch with
    | some gidN, some epoch =>
      let gid := UInt32.ofNat gidN
      let ctx : Ctx := { gid := gid, zone := thisZone, clock := clock, fence := fenceOf dst gid }
      if m.caveats.all (holdsCaveat ctx) then
        -- Takeover-monotone (`Hlc.recv`): the passport carries the source cluster's clock; merge it
        -- with this cluster's observed physical time so every stamp after the crossing strictly
        -- dominates both sides. A crossing ingests a clock it did not stamp, so it is a receive, not
        -- a send.
        let admitted := match Hlc.recv (Hlc.unpack p.ent.hlc) ⟨clock, 0⟩ clock with
          | some h => { p.ent with hlc := h.pack }
          | none => p.ent
        let s1 := EntityOps.assertEntity dst thisZone gid admitted
        .entered (Store.set s1 (fenceKey gid) (beBytes 8 epoch))
      else .fenced
    | _, _ => .forged

-- ── controls: RFD 2288 checks + one jurisdiction at a time, fenced, crash-recoverable ────────────

private def KEY_A : UInt32 := 1   -- cluster A's mint key id
private def KEY_B : UInt32 := 2   -- cluster B's mint key id
private def mkEnt (owner : UInt32) (p : Int64 × Int64 × Int64) : Ent :=
  { cls := .avatar, owner := owner, posUm := p, rot := (0,0,0), vel := (0,0,0), accel := (0,0,0),
    hlc := Hlc.pack ⟨1000, 0⟩, subIndex := 0, payload := List.replicate EntityPacket.PAYLOAD_LEN 0 }
private def a0 : Store := EntityOps.assertEntity [] 1 5 (mkEnt 7 (100, 100, 100))
private def b0 : Store := []

-- Exit mints a transfer macaroon that verifies and carries the right caveats + the entity.
#guard (match exitTxn a0 1 5 7 2 KEY_A 1000 with
        | .exited a1 p => (!liveAt a1 1 5) && verify p.cap && p.ent.owner == 7
            && caveatVal p.cap .vm == some 5 && caveatVal p.cap .verb == some VERB_TRANSFER
            && caveatVal p.cap .object == some 2 && caveatVal p.cap .epoch == some 1
            && caveatVal p.cap .expires == some 1005
        | _ => false)
-- In transit: the entity is live in neither cluster.
#guard (match exitTxn a0 1 5 7 2 KEY_A 1000 with
        | .exited a1 _ => (!liveAt a1 1 5) && (!liveAt b0 2 5) | _ => false)
-- A full crossing lands the entity in the destination only (owner preserved), gone from the source.
#guard (match exitTxn a0 1 5 7 2 KEY_A 1000 with
        | .exited a1 p => (match entryTxn b0 p 2 1001 with
            | .entered b1 => liveAt b1 2 5 && (!liveAt a1 1 5)
                && (match read b1 2 5 with | some e => e.owner == 7 | none => false)
            | _ => false)
        | _ => false)
-- Takeover-monotone: the admitted clock advances past both the carried clock and this cluster's time.
#guard (match exitTxn a0 1 5 7 2 KEY_A 1000 with
        | .exited _ p => (match entryTxn b0 p 2 1001 with
            | .entered b1 => (match read b1 2 5 with
                | some e => Hlc.lt (Hlc.unpack p.ent.hlc) (Hlc.unpack e.hlc)
                    && Hlc.lt ⟨1001, 0⟩ (Hlc.unpack e.hlc) && e.hlc == Hlc.pack ⟨1001, 1⟩
                | none => false)
            | _ => false)
        | _ => false)
-- Crash between exit and entry is recoverable and never forks.
#guard (match exitTxn a0 1 5 7 2 KEY_A 1000 with
        | .exited a1 p => (!liveAt a1 1 5) && (!liveAt b0 2 5) &&
            (match entryTxn b0 p 2 1001 with | .entered b1 => liveAt b1 2 5 && !liveAt a1 1 5 | _ => false)
        | _ => false)
-- Replay is fenced (epoch caveat no longer strictly above the raised fence): no second copy.
#guard (match exitTxn a0 1 5 7 2 KEY_A 1000 with
        | .exited _ p => (match entryTxn b0 p 2 1001 with
            | .entered b1 => (match entryTxn b1 p 2 1001 with | .fenced => true | _ => false)
            | _ => false)
        | _ => false)
-- A stale-epoch macaroon is fenced at a cluster whose fence is already higher.
private def bAt2 : Store := Store.set (EntityOps.assertEntity [] 2 5 (mkEnt 7 (0,0,0))) (fenceKey 5) (beBytes 8 2)
#guard (match exitTxn a0 1 5 7 2 KEY_A 1000 with
        | .exited _ p => (match entryTxn bAt2 p 2 1001 with | .fenced => true | _ => false)
        | _ => false)
-- A non-owner cannot exit (ReBAC mint fails); a departed entity cannot be re-exited.
#guard (match exitTxn a0 1 5 99 2 KEY_A 1000 with | .denied => true | _ => false)
#guard (match exitTxn a0 1 5 7 2 KEY_A 1000 with
        | .exited a1 _ => (match exitTxn a1 1 5 7 3 KEY_A 1000 with | .denied => true | _ => false)
        | _ => false)
-- RFD 2288 control: a macaroon with one caveat CHANGED fails its HMAC check (forged).
#guard (match exitTxn a0 1 5 7 2 KEY_A 1000 with
        | .exited _ p =>
            let bad := { p with cap := { p.cap with
              caveats := p.cap.caveats.map (fun c => if c.kind == CaveatKind.object then { c with val := 99 } else c) } }
            (match entryTxn b0 bad 2 1001 with | .forged => true | _ => false)
        | _ => false)
-- RFD 2288 control: a macaroon with a caveat REMOVED fails too (forged).
#guard (match exitTxn a0 1 5 7 2 KEY_A 1000 with
        | .exited _ p =>
            let bad := { p with cap := { p.cap with caveats := p.cap.caveats.filter (·.kind != CaveatKind.epoch) } }
            (match entryTxn b0 bad 2 1001 with | .forged => true | _ => false)
        | _ => false)
-- RFD 2288 control: past the expiry, entry is refused (fenced).
#guard (match exitTxn a0 1 5 7 2 KEY_A 1000 with
        | .exited _ p => (match entryTxn b0 p 2 1006 with | .fenced => true | _ => false)
        | _ => false)
-- The capability names one object: a crossing to the wrong destination zone is fenced.
#guard (match exitTxn a0 1 5 7 2 KEY_A 1000 with
        | .exited _ p => (match entryTxn b0 p 3 1001 with | .fenced => true | _ => false)
        | _ => false)
-- RFD 2288 control: a narrowed (attenuated) macaroon still verifies and cannot do what the wider one
-- could -- a tighter expiry added by a relay is enforced, while the original still admits.
#guard (match exitTxn a0 1 5 7 2 KEY_A 1000 with
        | .exited _ p =>
            let narrowed := { p with cap := attenuate p.cap ⟨.expires, 1002⟩ }
            verify narrowed.cap
            && (match entryTxn b0 narrowed 2 1003 with | .fenced => true | _ => false)
            && (match entryTxn b0 p 2 1003 with | .entered _ => true | _ => false)
        | _ => false)
-- Round trip A→B→A: epochs rise monotonically, the entity ends in A only, B's copy is gone.
#guard (match exitTxn a0 1 5 7 2 KEY_A 1000 with
        | .exited a1 p1 => (match entryTxn b0 p1 2 1001 with
          | .entered b1 => (match exitTxn b1 2 5 7 1 KEY_B 2000 with
            | .exited b2 p2 => caveatVal p2.cap .epoch == some 2 && (match entryTxn a1 p2 1 2001 with
              | .entered a2 => liveAt a2 1 5 && !liveAt b2 2 5 && fenceOf a2 5 == 2
              | _ => false)
            | .denied => false)
          | _ => false)
        | _ => false)

end Hidama.Transfer
