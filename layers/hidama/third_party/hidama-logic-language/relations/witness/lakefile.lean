import Lake
open Lake DSL

-- The differential and frontier harness of relations/: random programs through both pipelines (the Lean -> Slang
-- -> C++ kernel natively and on FlowRV), searched with plausible-witness-dag.
package «relations-witness»

require «plausible-witness-dag» from git
  "https://github.com/fire/plausible-witness-dag.git" @ "160b94c9c6eed3bb9ebffce919fc6f989dcafba8"

lean_lib RelationsWitness

@[default_target] lean_exe relations_witness where
  root := `Main
