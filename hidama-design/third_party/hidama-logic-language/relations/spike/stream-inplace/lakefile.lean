import Lake
open Lake DSL

-- The spike as a native executable (no dependencies): lake build, then .lake/build/bin/spike.
package spike

@[default_target] lean_exe spike where
  root := `Spike
