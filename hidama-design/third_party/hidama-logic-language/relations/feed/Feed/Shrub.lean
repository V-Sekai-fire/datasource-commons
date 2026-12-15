-- SPDX-License-Identifier: Apache-2.0
import Feed.Run
/-!
# Tokens and shrubbery trees from the feeds' events

`lex_feed`'s events are `[start, line, col, bol]`, a character `[c]` and `[done, kind]`; the tokens print as
`vsrel_to_json --tokens` does. `group_feed`'s are `[tag]` (open), `[]` (close) and a leaf `[kind, characters]`; the
tree prints as `--shrubbery` does, the document's node open from the start.
-/
namespace Feed

def lexStart : String := "[#'idle, 1, 1, true, false, 0, 0]"
def groupStart : String := "[[#'start, #'multi, false, 0]]"

/-- A source's bytes as `lex_feed`'s items, the last one the end. -/
def charItems (bytes : ByteArray) : Array String :=
  (bytes.toList.toArray.map fun b => s!"[#'c, {b}]").push "[#'eof]"

def tokensText (evs : Array Sx) : String := Id.run do
  let mut toks : Array String := #[]
  let mut at_ : Array String := #[]
  let mut text : Array String := #[]
  for e in evs do
    match e with
    | .list #[.atom "start", .atom l, .atom c, .atom b] =>
      at_ := #[l, c, b]
      text := #[]
    | .list #[.atom "done", .atom k] =>
      toks := toks.push s!"({k} ({" ".intercalate text.toList}) {at_[0]!} {at_[1]!} {at_[2]!})"
    | .list #[.atom c] => text := text.push c
    | _ => pure ()
  return "(" ++ " ".intercalate toks.toList ++ ")"

/-- `vsrel_to_json --tokens` output as `group_feed`'s items. -/
def tokenItems (tokens : String) : Array String :=
  match readSx tokens with
  | .list ts => ts.map Sx.vsrel
  | _ => #[]

def quote (s : String) : String :=
  "\"" ++ String.join (s.toList.map fun c =>
    if c == '\\' then "\\\\" else if c == '"' then "\\\"" else if c == '\n' then "\\n" else c.toString) ++ "\""

def leafText (kind : String) (codes : Array Sx) : String :=
  if kind == "str" then quote (chars codes)
  else if kind == "op" then "(op " ++ chars codes ++ ")"
  else chars codes

def treeText (evs : Array Sx) : String := Id.run do
  let mut stack : Array (String × Array String) := #[("multi", #[])]
  let mut out := ""
  for e in evs do
    match e with
    | .list #[] =>
      let (tag, kids) := stack.back!
      stack := stack.pop
      let s := "(" ++ " ".intercalate (tag :: kids.toList) ++ ")"
      if stack.isEmpty then out := s
      else stack := stack.modify (stack.size - 1) fun (t, k) => (t, k.push s)
    | .list #[.atom tag] => stack := stack.push (tag, #[])
    | .list #[.atom kind, .list codes] =>
      stack := stack.modify (stack.size - 1) fun (t, k) => (t, k.push (leafText kind codes))
    | _ => pure ()
  return out

/-- The C++ reader's view of a source: `--tokens` or `--shrubbery`. -/
def cppText (t : Tools) (flag src : String) : IO String := do
  let out := t.build ++ "/feed/cpp.sexp"
  IO.FS.createDirAll (t.build ++ "/feed")
  let o ← run (t.build ++ "/vsrel_to_json") #[flag, src, out]
  if o.exitCode != 0 then throw <| IO.userError s!"vsrel_to_json {flag}: {o.stderr}"
  IO.FS.readFile out

def lexSource (t : Tools) (src : String) (piece : Nat) : IO String := do
  let (evs, _) ← feed t "lex_feed" (charItems (← IO.FS.readBinFile src)) lexStart piece
  return tokensText evs

def groupSource (t : Tools) (src : String) (piece : Nat) : IO String := do
  let items := tokenItems (← cppText t "--tokens" src)
  let (evs, state) ← feed t "group_feed" items groupStart piece
  if state != "[]" then throw <| IO.userError s!"the stack is {state} after the end"
  return treeText evs

end Feed
