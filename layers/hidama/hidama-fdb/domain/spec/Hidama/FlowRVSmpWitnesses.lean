import Hidama.FlowRVSmp
/-!
# hidama — runnable FlowRV multi-hart (SMP) witness DAG

Runs the parametric N-hart FlowRV witnesses through `Node.run` (the deterministic ladder plus the candidate check):
the laddered cross-hart counters (`AMOADD`, `LR`/`SC`, the racy + broken-`SC` controls, whose retry
needs the deeper budget), and the four-check gold/invariant/control nodes (atomics, FENCE handshake,
`mhartid`, parametric-in-N, N=1 continuity, determinism). The `#guard`s in `Hidama.FlowRVSmp` prove
the same outcomes at build time; this executable also checks each candidate.
-/
open Hidama.WitnessDag PlausibleWitnessDag Hidama.FlowRVSmp

def check {α} [Inhabited α] [Repr α] (n : Node α) : IO Unit := do
  let (_, _, trace) ← n.run
  IO.println s!"  {repr trace.outcome}  <-  {n.query} (L{trace.level})"
  unless (trace.outcome == n.expect) do
    throw <| IO.userError s!"witness '{n.query}' resolved to {repr trace.outcome}, expected {repr n.expect}"

def main : IO Unit := do
  IO.println "FlowRV SMP — cross-hart counters (laddered: LR/SC retry needs the deeper budget):"
  for n in smpCounterNodes do check n
  IO.println "FlowRV SMP — four-check witnesses (atomics / fence / mhartid / parametric-N / N=1 / determinism):"
  for n in smpNodes do check n
  IO.println s!"determinism (BUGGIFY sweep over schedules) holds: {smpFuzz}"
  IO.println "all FlowRV SMP witnesses resolved as asserted"
