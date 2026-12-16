import Lake
open Lake DSL

-- The drivers of std/shrubbery.vsrel's feed relations (lex_feed, group_feed) and their growth frontier: no
-- dependencies beyond Lean's core, so CI builds it quickly.
package «vsrel-feed»

lean_lib Feed

@[default_target] lean_exe vsrel_feed where
  root := `Main
