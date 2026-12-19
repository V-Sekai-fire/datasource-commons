import TrustLean.MicroC.FuncEval
/-!
# `rebac_landed`, specified, proved and emitted as C through Trust-Lean MicroC

A netphys authority commit (`rebacApply`) can come back `commit_unknown_result` (1021): the commit
*maybe* landed. Blindly re-applying would double-bump the clock and wrongly deny a RELEASE that in
fact committed, so the retry first asks a pure question of the rows it reads back on replay: do they
already hold what *my* action would have written? This models exactly that discriminator — one
predicate over the observed rows, returning `1` (landed) or `0` (not).

The predicate is the observed post-state of each action in the `hidama` authority model
(`Authority.lean`), projected to the `(holds, controls)` rows:

* **GRAB** (`action == 0`) writes `holds := player` and `controls(owner) := player`, so its rows are
  the satellite present, held by the player, with the player controlling.
* **TAKE** (`action == 1`) moves `controls := player` and leaves `holds` alone.
* **STATE** (`action == 2`) is the ordinary state push; it writes no authority row, and
  `controller == player` is its *precondition* (CommitTxn allows a state commit iff
  `writer == controls`), reused here as the post-state is unchanged.
* **RELEASE** (`action == 3`) clears `holds` and hands `controls` back to the server (id `0`).

Any other action code is not a replayable authority write, so it never reports landed. NOTE: equal
post-state is a faithful *landed* test only when the action's precondition excludes that post-state;
that holds cleanly for RELEASE but not for GRAB/TAKE/STATE (see `landedSpec`).

The function has no native op beyond `==` and `&&`, so the proved printer does not grow. The branches
each `return` a `uint32_t` literal (a `bool` cannot be assigned to a `uint32_t` local), which also
keeps the emitted C a plain dispatch.
-/

namespace RebacLanded
open TrustLean

/-- The reference predicate, in plain Lean: `true` when the observed rows already equal what the
    given action for `player` would have written. Operand order and grouping match the MicroC body
    so the emitted C computes this bit for bit.

    The clock row is deliberately not read: a landed commit has already bumped it, so it would always
    differ. RELEASE's precondition (`holds == player`) is disjoint from its post-state (holds absent),
    so for RELEASE equal rows mean landed. GRAB, TAKE and STATE can satisfy their post-state before
    committing — a re-grab by the holder, a re-take by the controller, a STATE push whose precondition
    is `controller == player` — so for those a `1` means "landed or already in that state". That is NOT
    the safe side on its own: a `1` on a commit that did NOT land makes the caller resolve and drop the
    write. Soundness for GRAB/TAKE/STATE comes entirely from the clock guard in NetphysCore.h
    (`clockValue == committedClock`), which this predicate does not model: a commit that did not land did
    not advance the clock, so the guard is false and the resolve cannot fire. This spec proves only that
    the emitted C computes this table; it does not prove the resolve correct. -/
def landedSpec (action player holder controller holdsPresent : UInt32) : Bool :=
  if action == 0 then (holdsPresent == 1) && (holder == player) && (controller == player)
  else if action == 1 then controller == player
  else if action == 2 then controller == player
  else if action == 3 then (holdsPresent == 0) && (controller == 0)
  else false

private def v (x : String) : MicroCExpr := .varRef x
private def bin (op : MicroCBinOp) (l r : MicroCExpr) : MicroCExpr := .binOp op l r
private def k (n : UInt32) : MicroCExpr := .litU32 n

/-- `1u` iff the condition holds, else `0u`. -/
private def answer (cond : MicroCExpr) : MicroCStmt :=
  .ite cond (.return_ (some (k 1))) (.return_ (some (k 0)))

/-- `uint32_t rebac_landed(action, player, holder, controller, holdsPresent)`: the replay
    discriminator as a straight dispatch on the action code. -/
def rebac_landed : MicroCFunc where
  name := "rebac_landed"
  ret := .u32
  params := [("action", .u32), ("player", .u32), ("holder", .u32), ("controller", .u32),
             ("holdsPresent", .u32)]
  locals := []
  body :=
    .ite (bin .eqOp (v "action") (k 0))
      (answer (bin .land (bin .land (bin .eqOp (v "holdsPresent") (k 1))
                                    (bin .eqOp (v "holder") (v "player")))
                         (bin .eqOp (v "controller") (v "player"))))
      (.ite (bin .eqOp (v "action") (k 1))
        (answer (bin .eqOp (v "controller") (v "player")))
        (.ite (bin .eqOp (v "action") (k 2))
          (answer (bin .eqOp (v "controller") (v "player")))
          (.ite (bin .eqOp (v "action") (k 3))
            (answer (bin .land (bin .eqOp (v "holdsPresent") (k 0))
                               (bin .eqOp (v "controller") (k 0))))
            (.return_ (some (k 0))))))

theorem rebac_landed_wf : WFFunc rebac_landed := by decide
theorem rebac_landed_roundtrip :
    parseMicroCFunc (microCFuncToString rebac_landed) = some rebac_landed :=
  master_func_roundtrip rebac_landed rebac_landed_wf

def args (action player holder controller holdsPresent : UInt32) : List Arg32 :=
  [.val (.w action), .val (.w player), .val (.w holder), .val (.w controller),
   .val (.w holdsPresent)]

set_option maxHeartbeats 8000000 in
/-- **The gate.** The emitted C computes `landedSpec` on every input: the `UInt32` evaluator of
    `rebac_landed` returns `1` exactly when the predicate holds, `0` otherwise. The proof reduces
    the evaluator to the comparisons the dispatch and the per-action checks turn on, then decides
    each one. -/
theorem rebac_landed_spec (action player holder controller holdsPresent : UInt32) :
    evalFuncS32 64 rebac_landed (args action player holder controller holdsPresent)
      = some (.w (if landedSpec action player holder controller holdsPresent then 1 else 0), []) := by
  simp [args, rebac_landed, answer, v, bin, k, evalFuncS32, bindArgs, declareLocals, evalS32B,
    evalS32BAt, evalS32BExpr, binOpS32, Store32.update, landedSpec, readBufs]
  rcases ha0 : (action == 0) with _ | _ <;> rcases ha1 : (action == 1) with _ | _ <;>
    rcases ha2 : (action == 2) with _ | _ <;> rcases ha3 : (action == 3) with _ | _ <;>
    rcases h1 : (holdsPresent == 1) with _ | _ <;> rcases h2 : (holder == player) with _ | _ <;>
    rcases h3 : (controller == player) with _ | _ <;> rcases h4 : (holdsPresent == 0) with _ | _ <;>
    rcases h5 : (controller == 0) with _ | _ <;> simp_all

-- The four defined action codes plus one out-of-range, each a direct instance of the gate.
theorem landed_grab (player holder controller holdsPresent : UInt32) :
    evalFuncS32 64 rebac_landed (args 0 player holder controller holdsPresent)
      = some (.w (if landedSpec 0 player holder controller holdsPresent then 1 else 0), []) :=
  rebac_landed_spec 0 player holder controller holdsPresent
theorem landed_take (player holder controller holdsPresent : UInt32) :
    evalFuncS32 64 rebac_landed (args 1 player holder controller holdsPresent)
      = some (.w (if landedSpec 1 player holder controller holdsPresent then 1 else 0), []) :=
  rebac_landed_spec 1 player holder controller holdsPresent
theorem landed_state (player holder controller holdsPresent : UInt32) :
    evalFuncS32 64 rebac_landed (args 2 player holder controller holdsPresent)
      = some (.w (if landedSpec 2 player holder controller holdsPresent then 1 else 0), []) :=
  rebac_landed_spec 2 player holder controller holdsPresent
theorem landed_release (player holder controller holdsPresent : UInt32) :
    evalFuncS32 64 rebac_landed (args 3 player holder controller holdsPresent)
      = some (.w (if landedSpec 3 player holder controller holdsPresent then 1 else 0), []) :=
  rebac_landed_spec 3 player holder controller holdsPresent
theorem landed_other (player holder controller holdsPresent : UInt32) :
    evalFuncS32 64 rebac_landed (args 4 player holder controller holdsPresent)
      = some (.w (if landedSpec 4 player holder controller holdsPresent then 1 else 0), []) :=
  rebac_landed_spec 4 player holder controller holdsPresent

def funcs : List MicroCFunc := [rebac_landed]

end RebacLanded
