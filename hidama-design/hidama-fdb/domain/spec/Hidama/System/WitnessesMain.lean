import Hidama.System.Schedules
/-!
# hidama — the `system-witnesses` executable

Runs the witness DAG of `Hidama.System.Witnesses` at the fixed Plausible seed, prints the release-reset
counterexample as a block for the fork's `lease_differential.cpp`, checks that the committed schedules
file is what the model generates, and reports the peak memory. The DAG is a module of its own, so
another witness executable can import it. `--write <path>` writes the schedules file and runs nothing
else.
-/

open Hidama.System in
def runWitnesses : IO Unit := do
  IO.println s!"system witnesses (Plausible seed {plausibleSeed})"
  let fencelessVerdict ← checkSeeded scheduleInstances scheduleSize (safeUnder fencelessConfig)
  let resettingVerdict ← checkSeeded scheduleInstances scheduleSize (safeUnder resettingConfig)
  let countingVerdict ← checkSeeded scheduleInstances scheduleSize (safeUnder countingConfig)
  let replayVerdict ← checkSeeded scheduleInstances scheduleSize (safeUnder replayConfig)
  let todayVerdict ← checkSeeded scheduleInstances scheduleSize (safeUnder netphysdTodayConfig)
  let anyAttemptVerdict ← checkSeeded scheduleInstances scheduleSize fun (s : Sched) =>
    !(anyAttemptConfig.run s.steps).falseBelief
  let green ← runDag [guardedCommitNode, leaseGoldNode,
    atMostOneWriterNode fencelessVerdict resettingVerdict countingVerdict, noFalseFenceNode replayVerdict,
    appliedMatchesLogNode todayVerdict anyAttemptVerdict, pinnedNode]
  match resettingVerdict with
  | .counterexample shown _ =>
    match Sched.parse shown with
    | some found =>
      IO.println "release-reset counterexample as a lease_differential.cpp block:"
      IO.println (forkReplay found.steps)
    | none => pure ()
  | _ => pure ()
  IO.println "schedules file"
  let current ← runCheck schedulesCurrent
  let stale ← runCheck schedulesStaleControl
  IO.println s!"system witnesses peak memory {← peakMemory}"
  unless green && current && stale do throw <| IO.userError "system witnesses are red"
  IO.println "all system witnesses resolved as asserted"

open Hidama.System in
def main (arguments : List String) : IO Unit := do
  match arguments with
  | [] => runWitnesses
  | ["--write", path] =>
    IO.FS.writeFile path (← generatedSchedules)
    IO.println s!"wrote {path}"
  | _ => throw <| IO.userError "usage: system-witnesses [--write <path>]"
