import Lake
open Lake DSL

-- The microKanren core written in Lean with LeanSlang, emitted as Slang, compiled to C++ by slangc.
package KanrenSlang where

require LeanSlang from git
  "https://github.com/V-Sekai-fire/lean-slang.git" @ "v0.0.5"

lean_lib KanrenSlang where

@[default_target] lean_exe emit_kanren where
  root := `EmitKanren
