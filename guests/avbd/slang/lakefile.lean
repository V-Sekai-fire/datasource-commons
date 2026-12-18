import Lake
open Lake DSL

package AvbdSlang where

require LeanSlang from git
  "https://github.com/V-Sekai-fire/lean-slang.git" @ "v0.0.5"

lean_lib AvbdSlang where

@[default_target] lean_exe emit_avbd where
  root := `EmitAvbd
