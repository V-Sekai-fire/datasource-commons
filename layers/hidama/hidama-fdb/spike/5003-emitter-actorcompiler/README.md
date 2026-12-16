# RFD66606-5003 — U2: emitter output through the Flow actor compiler

Confirms the emitter approach: a Lean handle-based AST emits plain Flow actors using four "sugars",
and a Flow-actor compile turns them into a `Future` state machine with no new syntax.

Under FoundationDB 8.0 the actor compiler is gone — Flow actors are C++20 coroutines — so the emitter
emits coroutine C++ (`co_await`) directly and the build carries no actor compiler, C# or Python. The
probes below are the original check against the pre-8.0 actor compiler; the sugar-to-`Future` mapping
they validate carries over to the coroutine form unchanged.

## Probes (representative emitter output, hand-written)

| Probe | Exercises | Expected |
|---|---|---|
| `emit_ok.actor.cpp` | await→`wait`, retry→status `loop`, choose→`select` (`when`), handle-FFI, `state` across waits | compiles; C# ≡ Python |
| `emit_return_in_loop.actor.cpp` | `return` from inside a `loop` | compiles (disproves the handoff's "no return inside a compound stmt" claim) |
| `emit_bad.actor.cpp` | an ACTOR with no `return` on a path | rejected `FAC1000` by both compilers |

## Apparatus

`run.sh` takes BOTH compilers from the same fork ref (`v-sekai-fire/main`, which carries
`flow/actorcompiler_py`), builds the C# one with `mcs`, runs both over every probe, and diffs the
output with the `#line N "path"` output-path normalized (that directive legitimately embeds the
output filename). Needs `mono`+`mcs` and `python3`; no FDB build.

```
FORK=/path/to/datasource-foundationdb ./run.sh
```

`flow/actorcompiler_py/parity.sh` in the fork is the full CI oracle (every `*.actor.cpp/.h` in the
tree, with and without `--generate-probes`, byte-exact); this is the spike-scale version.

## Result (2026-11-29)

`U2 SPIKE PASSED` — captured in `evidence/expected-run.txt`:
- `emit_ok`, `emit_return_in_loop`: C# exit 0, Python exit 0, **outputs byte-identical**.
- `emit_bad`: both non-zero with `FAC1000: Actor missingReturn fails to return a value` (the Python
  port appends `(line 12)` — a diagnostic-format delta, not a codegen one).

## Notes

- `FAC1000` is the actor compiler's single universal error code (not a specific rule). The emitter
  lint should mirror the compiler's real invariants ("every ACTOR returns a value"; `choose` is a
  compound of `when`s; `break`/`continue` only inside a loop; one `catch` per `try`).
- The compilers parse the ACTOR subset with **hand-written parsers** — libclang cannot parse
  `ACTOR`/`wait`/`choose` syntax, so it is not a candidate to replace them.
- Pending: `clang -fsyntax-only` of the generated `.g.cpp` against the fork's flow/fdbclient
  headers (the design's "gcc finish"), and updating the design-of-record, which predates the port.
