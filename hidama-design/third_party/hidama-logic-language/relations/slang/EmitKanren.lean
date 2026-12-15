import KanrenSlang.Search

/-- `emit_kanren`: the microKanren search kernel as Slang. -/
def main : IO Unit :=
  IO.println (LeanSlang.emit KanrenSlang.Search.searchModule)
