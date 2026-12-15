import Hidama.FlowRV
/-!
# hidama — runnable FlowRV frontier witness DAG

Runs the FlowRV witness DAG through `Node.run` (the deterministic ladder plus the candidate check): the RV64I core
(guest runs + ECALL ABI), the frontier layers M / A / Zicsr and the structure-only groups C / F-D /
V, each a three-check (gold + invariant + control) node, plus the frontier-coverage node. The
deterministic `#guard`s in `Hidama.FlowRV` prove the same outcomes at build time.
-/
open Hidama.WitnessDag PlausibleWitnessDag Hidama.FlowRV

def check {α} [Inhabited α] [Repr α] (n : Node α) : IO Unit := do
  let (_, _, trace) ← n.run
  IO.println s!"  {repr trace.outcome}  <-  {n.query} (L{trace.level})"
  unless (trace.outcome == n.expect) do
    throw <| IO.userError s!"witness '{n.query}' resolved to {repr trace.outcome}, expected {repr n.expect}"

def main : IO Unit := do
  IO.println "RV64I core — guests + ECALL ABI:"
  for n in reportNodes do check n
  for n in behaviourNodes do check n
  IO.println "frontier layers (M / A / Zicsr) + outer structure-only (C / F-D / V):"
  for n in isaNodes do check n
  IO.println "frontier coverage:"
  check nodeFrontier
  IO.println s!"frontier reached {frontierGroups.length} groups of {frontier.length}; maximal = {frontierTotal} mnemonics (riscv-opcodes c950683)"
  IO.println "candidate check — planted controls:"
  checkPlantedControls
  IO.println "all FlowRV frontier witnesses resolved as asserted"
