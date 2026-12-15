# Bootstrapping vsrel

The compiler is to be the minimum that bootstraps vsrel, written in Lean with LeanSlang as the KanrenSlang search is
(slang/): emitted as Slang and compiled to C++ by slangc (slang/gen.sh), like runtime/kanren_search.cpp. No
hand-written C++ compiler remains; everything else is written in vsrel.

## The minimum, in Lean with LeanSlang

- An S-expression reader: a source's bytes to the core's S-expressions (AST-lisp form), today compiler/sexp.h.
- A translator of the core to graph JSON: the six primitives (`event/apply`, `flow/case`, `type/match`,
  `match/fresh`, `type/tuple` and the empty list) with tabling, and the graph's entries (`event/onStart`, relations
  as custom events), today part of compiler/vsrel.cpp.
- The runtime that runs vsrel programs: the KanrenSlang kernel (runtime/, already Lean with LeanSlang) and what
  compiles a graph to its goal code, today compiler/vkrc.cpp.

Slang has no recursion and no heap, so each is written over buffers with explicit stacks, as Search.lean is.

## In vsrel

- Shrubbery's reader: source characters to the shrubbery tree, `(multi (group ...) ...)` as
  `vsrel_to_json --shrubbery` prints it. std/shrubbery.vsrel has the lexer (`lex`) and the grouping into groups,
  blocks and alternatives (`group_feed`), each matched in CI against the C++ reader for every source.
- The surface language: the shrubbery tree to the core's S-expressions (relation, run, conde, fresh, unification,
  lists and symbols, calls).
- The standard library's forms: KHR_interactivity's operations, statements and handlers (std/interactivity.vsrel
  names them and declares their shapes; compiler/vsrel_interactivity.h builds them today).

## Steps

1. Grouping in vsrel (done): `group_feed` matched against `vsrel_to_json --shrubbery` for every source, as the
   lexer is matched against `--tokens` in CI.
2. The core's S-expression form, and its reader and translator in Lean with LeanSlang, emitted to C++; every
   relational example compiles to the same graph through it as through today's compiler.
3. The surface language in vsrel: shrubbery tree to core S-expressions, checked the same way.
4. The standard library's forms in vsrel, checked by every example, the Calculator and the FlatZinc problems giving
   the same graphs.
5. Retire compiler/vsrel.cpp, compiler/vsrel_interactivity.h and compiler/sexp.h, then compiler/vkrc.cpp: the
   compiler is the LeanSlang S-expression reader and core translator, run with the vsrel stages it embeds (xxd) on the
   runtime.

## Limits to work within

- A guest fits in 128 MiB on FlowRV, as the OpenUSD guest (usd.elf) does: the runtime's buffers are 112 MiB at most
  (runtime/vkr_runtime.cpp checks it), a 24M-word heap and the rest sized from what the tests use at most (CI's
  problems, lexer and grouping runs and the examples: about 11k words of bindings, 6k of K, 1.2k of C, under 500 of
  every other buffer). A full buffer stops the run with "memory".
- The runtime tables every call, copying its terms: a relation that recurs down a list gives every call the rest of
  the list and every answer the rest of its result, which grows as the square of the list. Programs keep each call's
  terms small: the lexer and the grouping read one item at a time with a few numbers or a stack of open nodes as
  state, fed as a balanced tree, and the drivers (relations/feed, in Lean) carry the state across pieces (256
  characters, 128 tokens a run). notes/complexity.md lists every order of growth and its replacement; the largest,
  the runtime's linear table lookup, makes a run's time grow as the square of its calls.
- A choice costs about 25 steps and 170 heap words a branch, so a ten-way `conde` costs about 250 steps: decide a
  case once and pass it on (grouping finds a token's role once, not in every frame it passes through).
- The runtime's value operations are `add`, `sub`, `mul`, `div`, `rem`, `eq`, `lt` and `le`; there is no `and`, `or`
  or `select`, so choices compare and branch.
