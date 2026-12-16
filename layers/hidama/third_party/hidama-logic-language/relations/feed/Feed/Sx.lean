-- SPDX-License-Identifier: Apache-2.0
/-!
# The runtime's answers as S-expressions, and back to vsrel literals

The native runtime prints an answer as an S-expression of lists, words and numbers; a feed's state goes from one run
to the next as the vsrel literal of the state it printed.
-/
namespace Feed

inductive Sx where
  | atom : String → Sx
  | list : Array Sx → Sx
  deriving Inhabited, BEq

/-- The first S-expression of `s`. -/
def readSx (s : String) : Sx := Id.run do
  let mut stack : Array (Array Sx) := #[#[]]
  let mut cur := ""
  for c in s.toList do
    if c == '(' || c == ')' || c.isWhitespace then
      if !cur.isEmpty then
        stack := stack.modify (stack.size - 1) (·.push (.atom cur))
        cur := ""
      if c == '(' then
        stack := stack.push #[]
      else if c == ')' then
        let top := stack.back!
        stack := stack.pop
        stack := stack.modify (stack.size - 1) (·.push (.list top))
    else
      cur := cur.push c
  if !cur.isEmpty then
    stack := stack.modify (stack.size - 1) (·.push (.atom cur))
  return (stack[0]!)[0]!

def isInt (a : String) : Bool :=
  let d := if a.startsWith "-" then a.drop 1 else a
  !d.isEmpty && d.all Char.isDigit

/-- A printed value as a vsrel literal: lists as `[...]`, booleans and numbers as they are, words as symbols. -/
partial def Sx.vsrel : Sx → String
  | .list xs => "[" ++ ", ".intercalate (xs.toList.map Sx.vsrel) ++ "]"
  | .atom a => if a == "true" || a == "false" || isInt a then a else "#'" ++ a

/-- Character codes as text. -/
def chars (codes : Array Sx) : String :=
  String.ofList (codes.toList.map fun | .atom a => Char.ofNat a.toNat! | _ => '?')

end Feed
