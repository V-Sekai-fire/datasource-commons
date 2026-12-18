import Hidama.System.ReplicaPrediction
/-!
# hidama — the `takeover-witnesses` executable

Runs the witnesses of the minimal cluster's mechanisms at the fixed Plausible seed: the fenced
takeover and its pin (`Hidama.System.Takeover`), the speculative chain and its pin
(`Hidama.System.Chain`), client inputs (`Hidama.System.Inputs`), the miss count and its pin
(`Hidama.System.MissCount`), replica bootstrap and its pin (`Hidama.System.ReplicaBootstrap`), then
held entities across replica bootstrap and its pin (`Hidama.System.ReplicaPrediction`), and reports
the peak memory. It is a step of its own in CI, after `system-witnesses`, so these searches have their own
time budget.
-/
open Hidama.System in
def main : IO Unit := do
  IO.println s!"takeover witnesses (Plausible seed {plausibleSeed})"
  let keepsEpochVerdict ← checkSeeded scheduleInstances scheduleSize fun (s : Sched) =>
    !(keepsEpochConfig.run s.steps).splitBrain
  let restagedVerdict ← checkSeeded scheduleInstances scheduleSize fun (s : Sched) =>
    !(restagingConfig.run s.steps).restaged
  let countsFailedVerdict ← checkSeeded scheduleInstances scheduleSize fun (s : Sched) =>
    !(countsFailedReadsConfig.run s.steps).earlyTakeover
  let seedVerdict ← checkSeeded scheduleInstances scheduleSize fun (s : Sched) =>
    !(seedReplicaConfig.run s.steps).replicaUnsynced
  let posesOnlyVerdict ← checkSeeded scheduleInstances scheduleSize fun (s : HandSched) =>
    !(posesOnlyConfig.run s.steps).mispredicted
  let green ← runDag [fencedTakeoverNode keepsEpochVerdict, takeoverPinsNode, speculativeChainNode restagedVerdict,
    chainPinsNode, clientInputsNode, inputPinsNode, missCountNode countsFailedVerdict,
    missCountPinsNode, replicaBootstrapNode seedVerdict,
    replicaBootstrapPinsNode, replicaPredictionNode posesOnlyVerdict, replicaPredictionPinsNode]
  IO.println s!"takeover witnesses peak memory {← peakMemory}"
  unless green do throw <| IO.userError "takeover witnesses are red"
  IO.println "all takeover witnesses resolved as asserted"
