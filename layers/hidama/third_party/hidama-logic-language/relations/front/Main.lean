import YamlLd
open Lean

/-- `yamlld_to_json <in.yamlld> <out.json>`: the first YAML-LD document of a file, as compact JSON.
    `yamlld_to_json --render <in.json> <out.yamlld>`: a graph's JSON rendered as YAML-LD, the derived form. -/
def main (args : List String) : IO UInt32 := do
  match args with
  | ["--render", input, output] =>
    match Json.parse (← IO.FS.readFile input) with
    | .ok json => IO.FS.writeFile output (YamlLd.render json); return 0
    | .error e => IO.eprintln s!"yamlld_to_json: {input}: {e}"; return 1
  | [input, output] =>
    match ← YamlLd.readFile input with
    | .ok json => IO.FS.writeFile output (json.compress ++ "\n"); return 0
    | .error e => IO.eprintln s!"yamlld_to_json: {input}: {e}"; return 1
  | _ => IO.eprintln "usage: yamlld_to_json <in.yamlld> <out.json> | yamlld_to_json --render <in.json> <out.yamlld>"; return 2
