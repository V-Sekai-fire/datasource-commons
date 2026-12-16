import Hidama.System.Driver
/-!
# hidama — the system witnesses (the model slice, #80)

Witness-DAG nodes, each with gold, invariant, planted-false controls and seeded fuzz:

* `guarded-commit` — the write form over `Storage`: a claim commits, two writers begun on one
  snapshot cannot both commit, and an untracked read (the control) loses an update.
* `lease-gold` — the rule-evaluated lease matches the `IslandLease` fold op by op, the takeover
  included; the epoch stays monotone across release. Controls: the fence removed, a release that
  restarts the epoch, and a takeover that keeps the epoch.
* `at-most-one-writer` — under crash, partition, drop and `commitUnknown` schedules, no two nodes
  commit a tick under one island epoch, no node believes a commit that did not land, and the
  serialized history folds to the store. The same two controls must split the brain, and a driver
  that counts `commitUnknown` as success must believe a lost commit. Plausible shrinks each
  counterexample, the executable replays it and checks it is 1-minimal, and the breadth-first search
  gives the shortest one in a small scope that it also searches exhaustively, and finds clean, under
  the correct rules.
* `no-false-fence` — a driver that replays a request after `commitUnknown`, as fork
  `leaseCommitTick` does through `onError`, is never told it is fenced out of an island it still
  holds when it recognizes its own landed commit, and a lease that moved still fences it. The
  control is fork `main`'s replay, which reads that commit as fenced.
* `applied-matches-log` — owner loops that run a world, as netphysd does: each turn steps the world
  and commits the turn's payload. Under the same-attempt resend (the remedy on #116), the owner's
  world is always the durable log plus at most its one staged attempt, a node believes only payloads
  that landed, and no fence is false, also when a timed-out commit lands late. The controls are
  netphysd today, which steps again after `LEASE_CONFLICT`, and a loop that recognizes its own commit
  on any attempt while it steps again.
* `pinned-counterexamples` — the shrunk counterexamples, pinned as regression schedules.

The release-reset counterexample is printed as a block for the fork's `lease_differential.cpp`.
-/
namespace Hidama.System

open Hidama.Storage (Store)
open Hidama.RelEngine (Fact)
open Hidama.IslandLease (Record Op)

def correctConfig : SimConfig := { program := leaseProgram }
def fencelessConfig : SimConfig := { program := leaseProgram .removed .monotone }
def resettingConfig : SimConfig := { program := leaseProgram .ownerAndEpoch .resetsToOne }
def countingConfig : SimConfig := { program := leaseProgram, unknownHandling := .countAsSuccess }
def replayConfig : SimConfig := { program := leaseProgram, unknownHandling := .replay }
def recognizingConfig : SimConfig := { program := leaseProgram, unknownHandling := .replayRecognizingOwnCommit }
def netphysdTodayConfig : SimConfig := { program := leaseProgram, ownerLoop := .netphysdToday }
def anyAttemptConfig : SimConfig := { program := leaseProgram, ownerLoop := .recognizeAnyAttempt }
def resendConfig : SimConfig := { program := leaseProgram, ownerLoop := .resendSameAttempt }

/-- Plausible budgets: instances per property and the largest generated size. Counts, never time. -/
def scheduleInstances : Nat := 10000
def scheduleSize : Nat := 60
def opInstances : Nat := 2000
def opSize : Nat := 12

/-- The seeded corpus: 256 seeds from the Plausible seed on, fault schedules of 120 steps. -/
def corpusSeeds : List UInt64 := (List.range 256).map fun i => UInt64.ofNat (plausibleSeed + i)
def corpusLength : Nat := 120
def scheduleCorpus : List (List Step) := corpusSeeds.map (seededSchedule corpusLength)
def opCorpus : List OpSched := corpusSeeds.map seededOpSched

/-- Small scopes for the breadth-first search. Both controls split the brain inside `controlScope`;
    `faultScope` spends one of every boundary fault (drop, crash, cut, `commitUnknown`) and a release. -/
def controlScope : Budget := { ticks := 7, drops := 0, crashes := 0, cuts := 0, unknowns := 0, releases := 1 }
def faultScope : Budget := { ticks := 4, drops := 1, crashes := 1, cuts := 1, unknowns := 1, releases := 1 }
/-- Enough ticks for a lease to expire and move while a `commitUnknown` reply waits. -/
def tickScope : Budget := { ticks := 7, drops := 0, crashes := 0, cuts := 0, unknowns := 1, releases := 0 }
/-- Owner loops: enough ticks for a commit to time out, land late and be sent again. `turnScope` adds
    a drop, a crash and a `commitUnknown`; `releaseScope` has one tick less and a release instead of
    the crash. Neither has a cut: the step's time budget does not allow it. -/
def turnScope : Budget := { ticks := 6, drops := 1, crashes := 1, cuts := 0, unknowns := 1, releases := 0 }
def releaseScope : Budget := { ticks := 5, drops := 1, crashes := 0, cuts := 0, unknowns := 1, releases := 1 }
def searchLimit : Nat := 4000000

def countWhere {α : Type} (items : List α) (predicate : α → Bool) : Nat := (items.filter predicate).length

def require (condition : Bool) (message : String) : IO Unit :=
  unless condition do throw <| IO.userError message

/-! ## guarded-commit -/

def freeStore : Store := correctConfig.initial.store

def claimRequest (me now ttl : Nat) : List Fact := requestOfOp 0 (.claim me now ttl)

/-- Begin two claims on one snapshot and commit them in order: how many commit. -/
def commitsOfPair (beginWith : Program → List Fact → Store → Begin) (pair : Nat × Nat × Nat × Nat) : Nat :=
  let (first, second, firstNow, secondNow) := pair
  match beginWith leaseProgram (claimRequest first firstNow 2) freeStore,
        beginWith leaseProgram (claimRequest second secondNow 2) freeStore with
  | .ready firstTxn _, .ready secondTxn _ =>
    let (firstResult, live) := firstTxn.commit freeStore
    let (secondResult, _) := secondTxn.commit live
    countWhere [firstResult, secondResult] (· == .ok)
  | _, _ => 0

def claimPairs : List (Nat × Nat × Nat × Nat) :=
  [1, 2, 3].flatMap fun first => ([1, 2, 3].filter (· != first)).flatMap fun second =>
    (List.range 6).flatMap fun firstNow => (List.range 6).map fun secondNow => (first, second, firstNow, secondNow)

def seededPairs : List (Nat × Nat × Nat × Nat) := corpusSeeds.map fun seed =>
  match lcgDraws 4 seed with
  | [first, second, firstNow, secondNow] =>
    let firstNode := first % 3 + 1
    (firstNode, (firstNode + second % 2) % 3 + 1, firstNow % 11, secondNow % 11)
  | _ => (1, 2, 0, 0)

def guardedCommitNode : SysNode :=
  { name := "guarded-commit", deps := [],
    gold := { label := "gold: a claim on a free island commits (me, epoch 1, now + ttl)", run := do
      let cases := [1, 2, 3].flatMap fun me => (List.range 11).flatMap fun now => (List.range 4).map (me, now, ·)
      let wrong := cases.filter fun (me, now, ttl) =>
        match begin leaseProgram (claimRequest me now ttl) freeStore with
        | .ready txn _ =>
          match txn.commit freeStore with
          | (.ok, after) => recordOfStore after 0 !=
              some { lease := { island := 0, owner := me, epoch := 1, expiry := now + ttl }, tick := 0 }
          | _ => true
        | _ => true
      require wrong.isEmpty s!"claims that did not commit as expected: {wrong.take 3}"
      pure s!"{cases.length} claims, all committed" },
    invariant := { label := "invariant: two claims begun on one snapshot, exactly one commits", run := do
      let wrong := claimPairs.filter fun pair => commitsOfPair begin pair != 1
      require wrong.isEmpty s!"pairs where not exactly one committed: {wrong.take 3}"
      pure s!"{claimPairs.length} pairs, read set validated each time" },
    controls := [{ label := "control: an untracked read admits the stale second claim (lost update)", run := do
      match claimPairs.find? fun pair => commitsOfPair beginUntracked pair == 2 with
      | some pair => pure s!"caught: both claims committed for {pair}"
      | none => throw <| IO.userError "the untracked control never lost an update" }],
    fuzz := { label := "fuzz: seeded claim pairs, exactly one commits; untracked, both do", run := do
      let outcomes := seededPairs.map (commitsOfPair begin)
      let lost := countWhere seededPairs fun pair => commitsOfPair beginUntracked pair == 2
      require (outcomes.all (· == 1)) s!"a seeded pair did not commit exactly once: {outcomes.take 16}"
      require (lost > 0) "the untracked control lost no update on the seeded pairs"
      pure s!"{seededPairs.length} seeded pairs; the untracked control loses an update on {lost}" } }

/-! ## lease-gold -/

def opGoldControl (label : String) (program : Program) : Check :=
  { label, run := do
      let verdict ← checkSeeded opInstances opSize fun (s : OpSched) => opGold program s.start s.ops
      let (found, shown, shrinks) ← expectCounterexample verdict OpSched.parse
      require (!opGold program found.start found.ops) s!"the printed counterexample does not diverge: {shown}"
      require (opGold leaseProgram found.start found.ops) s!"the counterexample also fails the correct rules: {shown}"
      pure s!"caught after {shrinks} shrinks: {shown}" }

/-- Each op of a schedule with whether the fold writes it. -/
def foldOutcomes (s : OpSched) : List (Op × Bool) :=
  (s.ops.foldl (fun (state : Record × List (Op × Bool)) op =>
    (IslandLease.applyOp state.1 op, state.2 ++ [(op, IslandLease.writes state.1 op)])) (s.start, [])).2

def opKind : Op → String
  | .claim .. => "claim"
  | .renew .. => "renew"
  | .transfer .. => "transfer"
  | .commit .. => "commit"
  | .release .. => "release"
  | .takeover .. => "takeover"

def leaseGoldNode : SysNode :=
  { name := "lease-gold", deps := ["guarded-commit"],
    gold := { label := "gold: the rules match the IslandLease fold op by op", run := do
      let verdict ← checkSeeded opInstances opSize fun (s : OpSched) => opGold leaseProgram s.start s.ops
      expectHolds verdict (countWhere opCorpus fun s => !opGold leaseProgram s.start s.ops) opCorpus.length },
    invariant := { label := "invariant: the stored epoch never decreases, release included", run := do
      let verdict ← checkSeeded opInstances opSize fun (s : OpSched) => ruleEpochMonotone leaseProgram s.start s.ops
      expectHolds verdict (countWhere opCorpus fun s => !ruleEpochMonotone leaseProgram s.start s.ops)
        opCorpus.length },
    controls := [opGoldControl "control: fence removed diverges from the fold" (leaseProgram .removed .monotone),
                 opGoldControl "control: release resets the epoch to 1 diverges from the fold"
                   (leaseProgram .ownerAndEpoch .resetsToOne),
                 opGoldControl "control: a takeover that keeps the epoch diverges from the fold"
                   (leaseProgram .ownerAndEpoch .monotone .keepsEpoch)],
    fuzz := { label := "fuzz: seeded op corpus, clean, every op kind both written and refused, controls diverge", run := do
      require (opCorpus.all fun s => opGold leaseProgram s.start s.ops) "a seeded op schedule diverged"
      let outcomes := opCorpus.flatMap foldOutcomes
      let tally := ["claim", "renew", "transfer", "commit", "release", "takeover"].map fun kind =>
        let ofKind := outcomes.filter (opKind ·.1 == kind)
        (kind, countWhere ofKind (·.2), countWhere ofKind (!·.2))
      let oneSided := tally.filter fun (_, writes, refusals) => writes == 0 || refusals == 0
      let fenceless := countWhere opCorpus fun s => !opGold (leaseProgram .removed .monotone) s.start s.ops
      let resetting := countWhere opCorpus fun s => !opGold (leaseProgram .ownerAndEpoch .resetsToOne) s.start s.ops
      let keeping := countWhere opCorpus fun s =>
        !opGold (leaseProgram .ownerAndEpoch .monotone .keepsEpoch) s.start s.ops
      require oneSided.isEmpty s!"op kinds the corpus never both writes and refuses (kind, writes, refusals): {oneSided}"
      require (fenceless > 0 && resetting > 0 && keeping > 0)
        s!"a control never diverged on the corpus ({fenceless}, {resetting}, {keeping})"
      pure s!"{opCorpus.length} op schedules, (kind, writes, refusals) {tally}; controls diverge on {fenceless}, {resetting} and {keeping}" } }

/-! ## at-most-one-writer -/

def safeUnder (cfg : SimConfig) (s : Sched) : Bool := (cfg.run s.steps).safe

/-- Exhaustive and clean under `cfg`, and not toothless: a control breaks the property inside the
    same scope. -/
def searchClean (cfg : SimConfig) (name : String) (scope : Budget) (controlName : String) (control : SimConfig)
    (violated : SimState → Bool) : IO String := do
  let search := breadthFirst cfg (fun s => !s.safe) scope searchLimit
  match search.found with
  | some path => throw <| IO.userError s!"the {name} search found a violation: {Sched.render { steps := path }}"
  | none => require search.exhaustive s!"the {name} search stopped at {search.explored} states"
  match (breadthFirst control violated scope searchLimit).found with
  | some path => pure s!"{name} exhaustive and clean ({search.explored} states), where {controlName} breaks it in {path.length} steps"
  | none => throw <| IO.userError s!"{controlName} never breaks the property inside the {name}: the search has no teeth"

/-- A control's counterexample, replayed: it breaks the property under the control, is safe under the
    correct configuration, and no single step can be removed. -/
def validateViolation (cfg : SimConfig) (violated : SimState → Bool) (found : Sched) (shown : String)
    (correct : SimConfig := correctConfig) : IO Unit := do
  require (violated (cfg.run found.steps)) s!"the counterexample does not break the property on replay: {shown}"
  require (safeUnder correct found) s!"the counterexample is also unsafe under the correct configuration: {shown}"
  let reducible := (List.range found.steps.length).filter fun i => violated (cfg.run (found.steps.eraseIdx i))
  require reducible.isEmpty s!"the counterexample is not 1-minimal (removable steps {reducible}): {shown}"

/-- A planted-false control at the fixed seed: Plausible finds and shrinks a counterexample to `holds`,
    over schedules drawn as `α` draws them, the replay confirms it, and the breadth-first search gives
    the shortest one inside the scope. -/
def violationControlOver {α : Type} [Repr α] [Plausible.Shrinkable α] [Plausible.Arbitrary α] (label : String)
    (cfg : SimConfig)
    (violated : SimState → Bool) (scopeName : String) (scope : Budget) (verdict : Verdict) (correct : SimConfig)
    (holds : α → Bool) : Check :=
  { label, run := do
      let (found, shown, shrinks) ← expectCounterexample verdict Sched.parse
      validateViolation cfg violated found shown correct
      let again ← checkSeeded scheduleInstances scheduleSize holds
      match again with
      | .counterexample shownAgain _ => require (shownAgain == shown) "Plausible is not deterministic at the fixed seed"
      | _ => throw <| IO.userError "the second Plausible run did not find the counterexample"
      let search := breadthFirst cfg violated scope searchLimit
      match search.found with
      | some path =>
        pure s!"caught, {found.steps.length} steps after {shrinks} shrinks, 1-minimal: {shown}; shortest in the {scopeName}: {path.length} steps {Sched.render { steps := path }}"
      | none => throw <| IO.userError s!"no counterexample in the {scopeName} ({search.explored} states)" }

/-- `violationControlOver` for schedules drawn from the shared weight table. -/
def violationControl (label : String) (cfg : SimConfig) (violated : SimState → Bool) (scopeName : String)
    (scope : Budget) (verdict : Verdict) (correct : SimConfig := correctConfig)
    (holds : Sched → Bool := safeUnder cfg) : Check :=
  violationControlOver label cfg violated scopeName scope verdict correct holds

def atMostOneWriterNode (fencelessVerdict resettingVerdict countingVerdict : Verdict) : SysNode :=
  { name := "at-most-one-writer", deps := ["lease-gold"],
    gold := { label := "gold: the serialized history folds to the store (IslandLease fold)", run := do
      let verdict ← checkSeeded scheduleInstances scheduleSize fun (s : Sched) =>
        correctConfig.historyGold (correctConfig.run s.steps)
      expectHolds verdict (countWhere scheduleCorpus fun steps =>
        !correctConfig.historyGold (correctConfig.run steps)) scheduleCorpus.length },
    invariant := { label := "invariant: at most one writer per island epoch, no unknown counted as success", run := do
      let verdict ← checkSeeded scheduleInstances scheduleSize (safeUnder correctConfig)
      let summary ← expectHolds verdict (countWhere scheduleCorpus fun steps => !(correctConfig.run steps).safe)
        scheduleCorpus.length
      let control ← searchClean correctConfig "control scope" controlScope "fence removed" fencelessConfig (·.splitBrain)
      let faults ← searchClean correctConfig "fault scope" faultScope "release resets the epoch" resettingConfig
        (·.splitBrain)
      pure s!"{summary}; {control}; {faults}" },
    controls := [
      violationControl "control: fence removed splits the brain" fencelessConfig (·.splitBrain)
        "control scope" controlScope fencelessVerdict,
      violationControl "control: release resets the epoch to 1 splits the brain" resettingConfig (·.splitBrain)
        "control scope" controlScope resettingVerdict,
      violationControl "control: a driver that counts commitUnknown as success believes a lost commit"
        countingConfig (·.falseBelief) "fault scope" faultScope countingVerdict],
    fuzz := { label := "fuzz: seeded fault schedules, deterministic, clean, non-vacuous, controls split", run := do
      let runs := scheduleCorpus.map correctConfig.run
      require (scheduleCorpus.all fun steps => ({ config := correctConfig, schedule := steps } : Harness).deterministic)
        "a seeded schedule is not deterministic"
      require (runs.all (·.safe)) "a seeded schedule violated the invariant"
      let digests := (runs.map (·.digest)).eraseDups.length
      let failovers := countWhere runs fun s => s.writers.length ≥ 2
      let ticks := runs.foldl (fun total s => total + s.log.length) 0
      let fenceless := countWhere scheduleCorpus fun steps => (fencelessConfig.run steps).splitBrain
      let resetting := countWhere scheduleCorpus fun steps => (resettingConfig.run steps).splitBrain
      let counting := countWhere scheduleCorpus fun steps => (countingConfig.run steps).falseBelief
      require (digests > 1) "every seeded schedule reached one state: the schedule is no freedom"
      require (failovers > 0) "no seeded schedule had two writers (no failover happened)"
      require (fenceless > 0 && resetting > 0) s!"a control never split the brain on the corpus ({fenceless}, {resetting})"
      require (counting > 0) "the counting driver never believed a lost commit on the corpus"
      pure s!"{scheduleCorpus.length} schedules, {digests} distinct end states, {ticks} committed ticks, {failovers} with failover; controls split {fenceless} and {resetting}; the counting driver believes a lost commit on {counting}" } }

/-! ## no-false-fence -/

def noFalseFenceNode (replayVerdict : Verdict) : SysNode :=
  { name := "no-false-fence", deps := ["at-most-one-writer"],
    gold := { label := "gold: under the recognizing replay, the serialized history folds to the store", run := do
      let verdict ← checkSeeded scheduleInstances scheduleSize fun (s : Sched) =>
        recognizingConfig.historyGold (recognizingConfig.run s.steps)
      expectHolds verdict (countWhere scheduleCorpus fun steps =>
        !recognizingConfig.historyGold (recognizingConfig.run steps)) scheduleCorpus.length },
    invariant := { label := "invariant: the recognizing replay is never fenced out of an island it holds", run := do
      let verdict ← checkSeeded scheduleInstances scheduleSize (safeUnder recognizingConfig)
      let summary ← expectHolds verdict (countWhere scheduleCorpus fun steps => !(recognizingConfig.run steps).safe)
        scheduleCorpus.length
      let faults ← searchClean recognizingConfig "fault scope" faultScope "fork main's replay" replayConfig
        (·.falseFence)
      pure s!"{summary}; {faults}" },
    controls := [violationControl "control: fork main's replay reads its own landed commit as fenced" replayConfig
      (·.falseFence) "fault scope" faultScope replayVerdict recognizingConfig],
    fuzz := { label := "fuzz: the recognizing replay finds its own landed commit and is still fenced when the lease moved; fork main's replay is caught", run := do
      let runs := scheduleCorpus.map recognizingConfig.run
      let recognized := countWhere (runs.flatMap (·.verdicts)) (!·.fenced)
      let falseFences := countWhere scheduleCorpus fun steps => (replayConfig.run steps).falseFence
      require (runs.all (·.safe)) "a seeded schedule is unsafe under the recognizing replay"
      require (recognized > 0) "the recognizing replay never found its own commit landed on the corpus"
      require (falseFences > 0) "fork main's replay was never falsely fenced on the corpus"
      let trueFence (s : SimState) : Bool := s.verdicts.any fun v => v.fenced && !v.leaseHeld
      match (breadthFirst recognizingConfig trueFence tickScope searchLimit).found with
      | none => throw <| IO.userError "a lease that moved never fences the recognizing replay inside the tick scope"
      | some path =>
        let run := recognizingConfig.run path
        require (trueFence run && run.safe) s!"the moved-lease fence does not replay safely: {Sched.render { steps := path }}"
        pure s!"{scheduleCorpus.length} schedules; the recognizing replay found its own landed commit {recognized} times; fork main's replay is falsely fenced on {falseFences}; a lease that moved fences the recognizing replay in {path.length} steps {Sched.render { steps := path }}" } }

/-! ## applied-matches-log -/

/-- #129's moved-lease schedule: B claims after A's lease expired, so A's replay is truly fenced. -/
def movedLeaseFence : String :=
  "[tick(A) deliver(0) tick(B) tick(B) tick(B) deliver(0) tick(A) deliver(0) unknown(0,applied) deliver(1)]"

def appliedMatchesLogNode (todayVerdict anyAttemptVerdict : Verdict) : SysNode :=
  { name := "applied-matches-log", deps := ["no-false-fence"],
    gold := { label := "gold: under the same-attempt resend, the serialized history folds to the store", run := do
      let verdict ← checkSeeded scheduleInstances scheduleSize fun (s : Sched) =>
        resendConfig.historyGold (resendConfig.run s.steps)
      expectHolds verdict (countWhere scheduleCorpus fun steps =>
        !resendConfig.historyGold (resendConfig.run steps)) scheduleCorpus.length },
    invariant := { label := "invariant: under the same-attempt resend, the owner's world is the log plus at most its one staged attempt, each belief has the logged payload, and no fence is false", run := do
      let verdict ← checkSeeded scheduleInstances scheduleSize (safeUnder resendConfig)
      let summary ← expectHolds verdict (countWhere scheduleCorpus fun steps => !(resendConfig.run steps).safe)
        scheduleCorpus.length
      let turns ← searchClean resendConfig "turn scope" turnScope "netphysd today" netphysdTodayConfig (·.broken)
      let releases ← searchClean resendConfig "release scope" releaseScope "netphysd today" netphysdTodayConfig
        (·.broken)
      pure s!"{summary}; {turns}; {releases}" },
    controls := [
      violationControl "control: netphysd today steps its world again after LEASE_CONFLICT" netphysdTodayConfig
        (·.broken) "turn scope" turnScope todayVerdict resendConfig,
      violationControl "control: recognizing any attempt believes a payload that did not land" anyAttemptConfig
        (·.falseBelief) "turn scope" turnScope anyAttemptVerdict resendConfig
        fun s => !(anyAttemptConfig.run s.steps).falseBelief],
    fuzz := { label := "fuzz: the resend recognizes its own commit on a later turn, also one that landed after its wait timed out, and a moved lease still fences it; both controls are caught, and netphysd today is falsely fenced across turns", run := do
      let runs := scheduleCorpus.map resendConfig.run
      let verdicts := runs.flatMap (·.verdicts)
      let laterTurn := countWhere verdicts fun v => !v.fenced && !v.replayed
      let trueFences := countWhere verdicts fun v => v.fenced && !v.leaseHeld
      let steps := runs.foldl (fun total r => r.nodes.foldl (fun t n => t + n.turns) total) 0
      let today := countWhere scheduleCorpus fun steps => (netphysdTodayConfig.run steps).broken
      let anyAttempt := countWhere scheduleCorpus fun steps => (anyAttemptConfig.run steps).falseBelief
      require (runs.all (·.safe)) "a seeded schedule is unsafe under the same-attempt resend"
      require (laterTurn > 0) "no resend recognized its own commit on a later turn on the corpus"
      require (today > 0 && anyAttempt > 0) s!"a control was never caught on the corpus ({today}, {anyAttempt})"
      let moved ← match Sched.parse movedLeaseFence with
        | some found => pure found
        | none => throw <| IO.userError "the moved-lease schedule does not parse"
      let fenced := resendConfig.run moved.steps
      require (fenced.verdicts.any (fun v => v.fenced && !v.leaseHeld) && fenced.safe)
        "a lease that moved no longer fences the resend on #129's schedule"
      let crossTurn ← match (breadthFirst netphysdTodayConfig (·.falseFence) turnScope searchLimit).found with
        | some path => pure path
        | none => throw <| IO.userError "netphysd today is never falsely fenced across turns inside the turn scope"
      let resent := resendConfig.run crossTurn
      require (resent.safe && resent.verdicts.any fun v => !v.fenced && !v.replayed)
        s!"the resend does not recognize its late-landed commit on {Sched.render { steps := crossTurn }}"
      pure s!"{scheduleCorpus.length} schedules, {steps} world steps; the resend recognized its own commit on a later turn {laterTurn} times and was truly fenced {trueFences} times; netphysd today breaks a property on {today}, and recognizing any attempt believes a payload that did not land on {anyAttempt}; #129's moved-lease schedule still fences the resend; netphysd today is falsely fenced across turns in {crossTurn.length} steps {Sched.render { steps := crossTurn }}, where the commit lands after the wait timed out and the resend recognizes it" } }

/-! ## The fork replay -/

/-- The committed lease calls of the release-reset counterexample, in store order, as a block for
    `main` of the fork's `lease_differential.cpp`. Each call expects the monotone release (owner 0,
    epoch + 1); fork `main` clears the key instead, so the reclaim restarts at epoch 1. -/
def forkReplay (steps : List Step) : String := Id.run do
  let committed := ((resettingConfig.run steps).history.filter (·.2)).filterMap fun entry => opOfRequest entry.1
  let mut store := storeOfRecord correctConfig.freeRecord
  let mut lines : Array String := #[
    "\t// hidama system-witnesses (#80), Plausible seed 0x5EED: the release-reset counterexample, shrunk.",
    "\t// Expected: the monotone release (owner 0, epoch + 1). Fork main clears the key on release, so the",
    "\t// reclaim restarts at epoch 1 and a second owner commits under epoch 1.",
    "\t{",
    "\t\tseed(store, RefRecord{ 0, 0, 0, 0 });" ]
  for op in committed do
    let (wrote, after) := serialStep store op
    store := after
    let r := (recordOfStore after 0).getD correctConfig.freeRecord
    lines := lines.push
      s!"\t\t\{ MemTxn tx\{ &store, \{} }; {call op} expectRec(\"release-reset: {renderOp op}\", readRec(store), RefRecord\{ {r.lease.owner}, {r.lease.epoch}, {r.lease.expiry}, {r.tick} }, {result op}, {wrote}); }"
  lines := lines.push "\t}"
  return "\n".intercalate lines.toList
where
  serialStep (store : Store) (op : Op) : Bool × Store :=
    match begin leaseProgram (requestOfOp 0 op) store with
    | .ready txn _ =>
      match txn.commit store with
      | (.ok, after) => (true, after)
      | _ => (false, store)
    | _ => (false, store)
  call : Op → String
    | .claim me now ttl => s!"netphys::ClaimResult c = netphys::leaseClaim(tx, ZONE, {me}, {now}, {ttl}).get();"
    | .renew me e now ttl => s!"bool w = netphys::leaseRenew(tx, ZONE, {me}, {e}, {now}, {ttl}).get();"
    | .transfer frm dst e now ttl => s!"bool w = netphys::leaseTransfer(tx, ZONE, {frm}, {e}, {dst}, {now}, {ttl}).get();"
    | .commit me e prevTick now ttl =>
      s!"int o = netphys::leaseCommitTick(tx, ZONE, {me}, {e}, {prevTick}, {now}, {ttl}, \{}).get();"
    | .release me e => s!"bool w = netphys::leaseRelease(tx, ZONE, {me}, {e}).get();"
    | .takeover me o e t now ttl =>
      s!"bool w = netphys::leaseTakeover(tx, ZONE, {me}, {o}, {e}, {t}, {now}, {ttl}).get();"
  result : Op → String
    | .claim .. => "c.claimed"
    | .commit .. => "o == netphys::LEASE_COMMITTED"
    | _ => "w"

/-! ## pinned-counterexamples -/

/-- The shrunk counterexamples of the controls at seed 0x5EED, pinned as regression schedules. -/
def pinnedFenceless : String :=
  "[tick(B) crash(A) tick(A) deliver(0) tick(A) deliver(0) recover(A) tick(A) deliver(0) tick(B) deliver(0) deliver(0) tick(A) tick(A) deliver(1)]"
def pinnedResetting : String :=
  "[tick(B) deliver(0) deliver(0) tick(B) deliver(0) deliver(0) release(B) deliver(0) tick(A) deliver(0) deliver(0) deliver(0) tick(A) unknown(0,applied)]"
def pinnedCounting : String := "[tick(A) deliver(0) deliver(0) tick(A) unknown(0,lost) deliver(0)]"
def pinnedReplay : String := "[tick(A) deliver(0) deliver(0) tick(A) unknown(0,applied) deliver(0)]"
def pinnedToday : String := "[tick(A) deliver(0) deliver(0) tick(A) tick(A) tick(A)]"
def pinnedAnyAttempt : String := "[tick(B) deliver(0) deliver(0) tick(B) deliver(0) tick(B) tick(B) tick(B)]"

/-- A pinned schedule, the control it breaks, how it breaks it, and the correct configuration it is
    safe under. -/
structure Pin where
  name     : String
  config   : SimConfig
  violated : SimState → Bool
  schedule : String
  correct  : SimConfig := correctConfig

def pins : List Pin := [
  { name := "fence removed", config := fencelessConfig, violated := (·.splitBrain), schedule := pinnedFenceless },
  { name := "release resets the epoch", config := resettingConfig, violated := (·.splitBrain),
    schedule := pinnedResetting },
  { name := "commitUnknown counted as success", config := countingConfig, violated := (·.falseBelief),
    schedule := pinnedCounting },
  { name := "fork main's replay", config := replayConfig, violated := (·.falseFence), schedule := pinnedReplay,
    correct := recognizingConfig },
  { name := "netphysd today", config := netphysdTodayConfig, violated := (·.broken), schedule := pinnedToday,
    correct := resendConfig },
  { name := "recognizing any attempt", config := anyAttemptConfig, violated := (·.falseBelief),
    schedule := pinnedAnyAttempt, correct := resendConfig }]

/-- A payload as the node letter and its turn, as in `A2`; a node without a world sends none (`-`). -/
def renderPayload (payload : Payload) : String :=
  match payload.node with
  | 0 => "-"
  | node => s!"{nodeLetter (node - 1)}{payload.turn}"

def parsePinned (text : String) : IO Sched :=
  match Sched.parse text with
  | some s => pure s
  | none => throw <| IO.userError s!"a pinned schedule does not parse: {text}"

/-- Seeded neighbours of a schedule: one step deleted, or one seeded step inserted. -/
def neighbours (steps : List Step) (seed : UInt64) : List (List Step) :=
  (lcgDraws 64 seed).flatMap fun draw =>
    let position := draw % (steps.length + 1)
    let inserted := pickStep (draw / 64 % stepWeightTotal) (draw / 16 % 4) stepKinds
    [steps.eraseIdx position, steps.take position ++ [inserted] ++ steps.drop position]

/-- A node of pinned schedules: under its correct configuration each history folds to the store and
    stays safe, its seeded neighbours too; under its control each breaks the property, 1-minimal. -/
def pinsNode (name : String) (deps : List String) (pinned : List Pin) : SysNode :=
  { name, deps,
    gold := { label := "gold: under its correct configuration each pinned history folds to the store", run := do
      let epochs ← pinned.mapM fun pin => do
        let s ← parsePinned pin.schedule
        let run := pin.correct.run s.steps
        require (pin.correct.historyGold run) s!"the {pin.name} pin's history does not fold to the store"
        pure s!"{pin.name}: tick epochs {run.log.map (·.epoch)}"
      pure (", ".intercalate epochs) },
    invariant := { label := "invariant: each pinned schedule is safe under its correct configuration", run := do
      for pin in pinned do
        let s ← parsePinned pin.schedule
        require (safeUnder pin.correct s) s!"the {pin.name} pin is unsafe under its correct configuration"
      pure s!"{pinned.length} pins safe" },
    controls := pinned.map fun pin =>
      { label := s!"control: the {pin.name} pin breaks the property", run := do
          let s ← parsePinned pin.schedule
          validateViolation pin.config pin.violated s pin.schedule pin.correct
          let run := pin.config.run s.steps
          let writers := run.log.map fun e => (e.writer, e.epoch)
          let unlanded := run.nodes.flatMap fun node =>
            (node.believed.filter (!run.log.contains ·)).map fun e => (e.writer, e.epoch, e.tick, renderPayload e.payload)
          let fences := (run.verdicts.filter (·.fenced)).map fun v => (v.node, v.epoch, v.leaseHeld)
          let worlds := (run.nodes.filter (·.worldUp)).map fun node => (node.id, node.applied.map renderPayload)
          pure s!"broken ({", ".intercalate run.brokenProperties}), 1-minimal, (writer, epoch) log {writers}, logged payloads {run.log.map (renderPayload ·.payload)}, worlds (node, applied) {worlds}, believed but not landed (writer, epoch, tick, payload) {unlanded}, fenced (node, epoch, lease held) {fences}" },
    fuzz := { label := "fuzz: seeded neighbours of each pin stay safe under its correct configuration", run := do
      let counts ← pinned.mapM fun pin => do
        let s ← parsePinned pin.schedule
        let near := neighbours s.steps plausibleSeed.toUInt64
        let unsafeNear := countWhere near fun steps => !(pin.correct.run steps).safe
        require (unsafeNear == 0)
          s!"{unsafeNear} neighbours of the {pin.name} pin are unsafe under its correct configuration"
        pure near.length
      pure s!"{counts.foldl (· + ·) 0} neighbours, all safe" } }

def pinnedNode : SysNode :=
  pinsNode "pinned-counterexamples" ["at-most-one-writer", "no-false-fence", "applied-matches-log"] pins

end Hidama.System
