import Lake
open Lake DSL

-- yamlld_to_json: the canonical YAML-LD form of a behavior graph to the JSON vkrc reads.
package «relations-front»

require «lean-yaml-ld» from git "https://github.com/V-Sekai-fire/lean-yaml-ld" @ "df1e643"

lean_exe yamlld_to_json where
  root := `Main
