import Hidama.RelEngine
/-!
# hidama — runnable RelEngine frontier witness DAG

Runs the RelEngine witness DAG through `Node.run` (the deterministic ladder plus the candidate check): the
irreducible kernel (fact lookup, unification, one resolution step, the bounded fixpoint driver), the
`content_type` composition, and the outward frontier (recursion, …), each with its planted-false
control and a BUGGIFY-style fuzz hypothesis node. The deterministic `#guard`s in `Hidama.RelEngine`
(via `Node.holds`) prove the same outcomes at build time; this also checks each candidate.
-/
open Hidama.WitnessDag PlausibleWitnessDag Hidama.RelEngine

def check {α} [Inhabited α] [Repr α] (n : Node α) : IO Unit := do
  let (_, _, trace) ← n.run
  IO.println s!"  {repr trace.outcome}  <-  {n.query} (L{trace.level})"
  unless (trace.outcome == n.expect) do
    throw <| IO.userError s!"witness '{n.query}' resolved to {repr trace.outcome}, expected {repr n.expect}"

def main : IO Unit := do
  IO.println "RelEngine frontier — gold / control query nodes:"
  for n in queryNodes do check n
  IO.println "BUGGIFY-style fuzz hypothesis nodes:"
  for n in fuzzNodes do check n
  IO.println "all RelEngine frontier witnesses resolved as asserted"
