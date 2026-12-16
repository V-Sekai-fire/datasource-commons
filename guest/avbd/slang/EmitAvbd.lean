import AvbdSlang.Contacts

def main (args : List String) : IO Unit :=
  match args with
  | ["contacts"] => IO.println (LeanSlang.emit AvbdSlang.contactsModule)
  | _ => IO.println (LeanSlang.emit AvbdSlang.solveModule)
