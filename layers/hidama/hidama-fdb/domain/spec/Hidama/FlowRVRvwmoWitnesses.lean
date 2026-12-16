import Hidama.FlowRVRvwmo
/-!
# hidama — runnable FlowRV weak-memory (RVWMO) litmus witnesses

Runs the RVWMO four-check litmus witnesses through `Node.run` (the deterministic ladder plus the candidate check):
MP and SB (where FENCE earns its keep — the weak outcome is reachable without the fence, forbidden
with it), WRC and LB (forbidden regardless, by multi-copy atomicity / no load→store speculation),
atomicity, and determinism. The `#guard`s in `Hidama.FlowRVRvwmo` prove the same outcomes at build
time by exhaustive search over the schedule space; this executable also checks each candidate.
-/
open Hidama.WitnessDag PlausibleWitnessDag Hidama.FlowRVRvwmo

def check {α} [Inhabited α] [Repr α] (n : Node α) : IO Unit := do
  let (_, _, trace) ← n.run
  IO.println s!"  {repr trace.outcome}  <-  {n.query} (L{trace.level})"
  unless (trace.outcome == n.expect) do
    throw <| IO.userError s!"witness '{n.query}' resolved to {repr trace.outcome}, expected {repr n.expect}"

def main : IO Unit := do
  IO.println "FlowRV RVWMO — litmus witnesses (MP/SB fence-matters; WRC/LB forbidden; atomicity; determinism):"
  for n in rvwmoNodes do check n
  IO.println s!"MP weak (flag=1,data=0) reachable unfenced={(mpOuts false).contains (1,0)} fenced={(mpOuts true).contains (1,0)}"
  IO.println s!"SB weak (0,0) reachable        unfenced={(sbOuts false).contains (0,0)} fenced={(sbOuts true).contains (0,0)}"
  IO.println "all FlowRV RVWMO litmus witnesses resolved as asserted"
