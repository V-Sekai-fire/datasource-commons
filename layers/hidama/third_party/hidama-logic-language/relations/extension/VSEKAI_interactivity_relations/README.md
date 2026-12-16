<!--
SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>
SPDX-License-Identifier: Apache-2.0
-->
# VSEKAI\_interactivity\_relations

## Contributors

- K. S. Ernest (iFire) Lee, V-Sekai

## Status

Draft

## Dependencies

Written against the glTF 2.0 spec. Requires the `KHR_interactivity` extension.

## Concepts

### Terms

A *term* is an unbound logic variable, an integer, a float, a boolean, a symbol, the empty list or a pair of two
terms. Inline values of the `KHR_interactivity` types `int`, `float` and `bool` are terms. The *empty list* is the
term type's type-default, as null is the type-default of `ref`: a value source with the term type and no `value`
or `node`, and an unset variable of the term type. A list is a chain of pairs
ending in it.

`KHR_interactivity` leaves the `value` of a custom type to the extension that defines it. A term constant is an
inline value of the term type whose `value` array holds one JSON value: `null` is the empty list; a string is the
symbol with that name (`KHR_interactivity` has no string values, so an implementation interns the names and two
symbols are equal when their names are); `true` and `false` are booleans; a number is an `int` unless it is
written with a fraction or an exponent, then a `float`; an array is the list of its items. For example,
`{ "type": 3, "value": [[1, "a", [2.5]]] }` is the list `(1 a (2.5))` when type 3 is the term type.

Value sockets that carry terms use a custom type, declared in the graph's `types` array with an empty extension
object that marks it as the term type:

```json
{ "signature": "custom", "extensions": { "VSEKAI_interactivity_relations": {} } }
```

### The core and the standard library

The language is six primitives, `event/apply`, `flow/case`, `type/match`, `match/fresh`, `type/tuple` and the
empty list, with tabling; its search is KanrenSlang, written in Lean with LeanSlang. Everything else a graph does,
it does with `KHR_interactivity`'s own operations, which the text form's standard library provides: each pure
operation is called by its name, and flow, variable, pointer and event operations have statements (see
*Appendix: Text Form*). The text form is a Lisp-1: one namespace holds variables, lets, parameters, relations, custom
events and the library's operations, a name means one thing, and a call means the same wherever it is written.

### States, goals and answers

A *state* is a substitution (the bindings of logic variables), the graph's custom variables and the
messages logged so far. A *goal* maps a state to a stream of states. Every flow socket starts a goal; an
unconnected output flow socket is the goal that succeeds once, unchanged, as `KHR_interactivity` ends a
flow there.

An *answer* is a state at the end of the goal that `event/onStart` starts. Answers are produced in the
order microKanren gives: depth first within a choice, and alternating between the choices of a
`flow/case` whenever a relation call suspends. Streams are lazy, as `clojure.core.logic`'s are: a stream is
computed only as far as it is examined, and a suspended call is resolved (its table looked up or made) when the
stream it is in next reaches it. Tabling makes this observable, so it is part of the order.

### Relations

A *relation* is a custom event of the relational graph (see *Compatibility Profile*). Its parameters are the
event's values; its body is the flow from the `event/receive` node configured with the event, of which the
graph **MUST** contain exactly one. It is called by `event/apply`, configured with the event as `event/send` is.

## Extending the Root glTF Object

The root `extensions` object **MAY** contain a `VSEKAI_interactivity_relations` object:

```json
"extensions": {
  "VSEKAI_interactivity_relations": {
    "answers": 0,
    "graph": 1
  }
}
```

| Property | Type | Description | Required |
|---|---|---|---|
| `answers` | `integer` | How many answers each run of an entry (`event/onStart`, each `event/onTick`) is for; `0` means all of them. | No, default `1` |
| `graph` | `integer` | The behavior graph of the relational program (see *Compatibility Profile*). | Yes |

## Interaction with KHR\_interactivity

### KHR\_interactivity operations

Every `KHR_interactivity` operation keeps its meaning. `flow/sequence` is the conjunction of its output flows
in the socket order of `KHR_interactivity`; an unconnected output flow ends the flow, successfully. A flow is a
conjunction along a path, and where paths part they are alternatives. Where the arms of a `flow/case` or a
`flow/branch` meet again, at the node every one of their paths reaches (the choice's immediate post-dominator; a
path that fails counts as reaching every node), the choice is the conjunction of the disjunction of its arms, each
up to that node, with the flow from that node: `conj(disj(arm ...), rest)`, written once and run once per answer
of the choice. This fixes the order of answers, so it is part of the semantics;
`variable/get` and `variable/set` act on the custom variables of the state, so each answer has its own.
A term that is an `int`, `float` or `bool` value is that `KHR_interactivity` value; an operation of
`KHR_interactivity` given an unbound variable fails the goal.

### New operations

Each of these operations is declared with `"extension": "VSEKAI_interactivity_relations"` and its value
sockets, as `KHR_interactivity` requires of operations defined in another extension.

| | | |
|---|---|---|
| **Operation** | `flow/case` | Choice between alternatives |
| **Input flow sockets** | `in` | |
| **Output flow sockets** | `<any>` | One alternative per socket, in the socket order of `KHR_interactivity` |

The goal is the disjunction of the alternatives (microKanren's `mplus`). With no output flow sockets it
fails: the empty `flow/case` is failure.

| | | |
|---|---|---|
| **Operation** | `type/match` | Unification |
| **Input value sockets** | `<term> a`, `<term> b` | The terms to unify |
| **Output value sockets** | `bool value` | Whether they unify |

When `a` and `b` unify, the state continues with their unifier and `value` is `true`; otherwise the state is
unchanged and `value` is `false`. Unification **MUST** perform the occurs check: a variable never unifies with a pair
that contains it, so every term is a finite tree.

A *unification guard*, written `a == b` in the text form, is built from these operations: `type/match` feeds
a `flow/branch` whose `false` output flows to an empty `flow/case`, so a failed unification fails the goal.

| | | |
|---|---|---|
| **Operation** | `match/fresh` | Fresh logic variable |
| **Output value sockets** | `<term> value` | A variable, new on every activation of the entry whose flow reaches it |

| | | |
|---|---|---|
| **Operation** | `type/tuple` | Pair |
| **Input value sockets** | `<term> first`, `<term> rest` | |
| **Output value sockets** | `<term> value` | The pair of `first` and `rest` |

| | | |
|---|---|---|
| **Operation** | `event/apply` | Relation call |
| **Configuration** | `int event` | The custom event index of the relation |
| **Input flow sockets** | `in` | |
| **Input value sockets** | `<term> <value>` | One per value of the custom event |
| **Output flow sockets** | `out` | Activated once per answer of the relation |

A call activates the flow from the event's `event/receive` with its values bound to the input values. It is not
`event/send`, whose `out` is activated once, right after sending, whatever the receivers do. The call **MUST** be
delayed (microKanren's inverse-η delay), so recursive relations interleave instead of diverging.

### Events

`event/onStart` is the entry of the default graph. `event/onTick` is run once per tick on the state of the
first answer of the previous run, so custom variables persist from tick to tick; its `timeSinceStart` and
`timeSinceLastTick` values **MUST** be provided by the execution environment. Each run, of `event/onStart` or
of a tick, is for `answers` answers.

### Tabling

Every relation is tabled. A call whose input values are a new variant (equal up to a renaming
of variables) runs the relation and records each answer that is not a variant of one already recorded. A
later call that is a variant of a recorded call **MUST** reuse the recorded answers, each with fresh
variables, and **MUST** resume when more are recorded. A reuse reads, oldest first, the answers recorded when it
starts; answers recorded after that reach it only when it resumes, as in `clojure.core.logic`. When every remaining alternative is waiting for
answers and none can resume, the search **MUST** end. The flow of a relation **MUST NOT** reach `debug/log` or
`variable/set`, since a reused answer carries the bindings of its parameters only; effects belong to
`event/onStart` and `event/onTick`.

### Limits

As `KHR_interactivity` requires of every graph, execution **MUST** be bounded in steps and memory; a
search that exceeds a bound ends without further answers.

## Compatibility Profile

Every asset that uses this extension **MUST** conform to the compatibility profile, so that it works, not only
loads, in an implementation that supports `KHR_interactivity` and no other extension.

- `VSEKAI_interactivity_relations` **MUST** be listed in `extensionsUsed` and **MUST NOT** be listed in
  `extensionsRequired`.
- The default graph of `KHR_interactivity` (its `graph` property) **MUST** use only `KHR_interactivity`
  operations, and **MUST** produce the same observable behavior as the relational program: the same
  `debug/log` messages in the same order, the same custom variable values, and the same effects through
  `pointer/set` and animation operations.
- The relational program **MUST** be the behavior graph named by the `graph` property of the root extension
  object. An implementation that supports this extension **MUST** run that graph instead of the default graph.
- A program that uses only `KHR_interactivity` operations is its own fallback: it **MUST NOT** use this
  extension at all.

A producer obtains the fallback graph in one of these ways:

1. **Baking.** When the program's answers do not depend on input known only at run time (custom events,
   ticks, the scene), the producer runs it and writes the answers as `KHR_interactivity` operations: an
   `event/onStart` followed by the `debug/log`, `variable/set` and `pointer/set` operations of the answers,
   in order.
2. **Lowering.** Otherwise the producer expands each operation of this extension into the reference
   `KHR_interactivity` graphs of *Reference Definitions*, over a bounded pool of custom variables.

The operations of this extension are declared with `extension`, `inputValueSockets` and
`outputValueSockets`, so a viewer without the extension must lower them into `KHR_interactivity`
reference graphs or bake the answers, as *Lowering* and *Baking* specify. A program that uses only
`KHR_interactivity` operations is its own fallback and must not use this extension at all.

## Reference Definitions

Each operation of this extension is to be defined by a reference graph of `KHR_interactivity` operations, which
*Lowering* uses. An implementation **MAY** implement an operation natively; its results **MUST** be those of the
reference graph. The reference graphs are not yet defined.

## JSON Schema

- [glTF.VSEKAI_interactivity_relations.schema.json](schema/glTF.VSEKAI_interactivity_relations.schema.json)
- [type.VSEKAI_interactivity_relations.schema.json](schema/type.VSEKAI_interactivity_relations.schema.json)

## Appendix: Text Form (Informative)

A program **MAY** be written as text in shrubbery notation (Racket Rhombus), one construct per
interactivity node or group of nodes. Text files use the extension `.vsrel`; the media type, if
registered, would be `text/vnd.vsekai.interactivity-relations`.

```
relation path(x, y):
  conde
  | edge(x, y)
  | fresh (z):
      path(x, z)
      edge(z, y)

run (q):
  path(#'a, q)
```

| Text | Interactivity nodes |
|---|---|
| `relation name(p, ...):` | a custom event `name` with values `p, ...` (names distinct) and its `event/receive` |
| `run (x, y):`, `run 4 (q):` | the default graph and `answers`; query variable names distinct |
| `on start:`, `on tick:` | `event/onStart`, `event/onTick` (`timeSinceStart`, `timeSinceLastTick` in scope) |
| `on select n:` | `event/onSelect` of KHR_node_selectability for node `n` and its subtree (`selectedNode` in scope) |
| `on name(p type, ...):`, `name(a, ...)` as a goal | a custom event `name` with typed values, its `event/receive` (`p` in scope), `event/send` |
| `a == b` (a goal) | a unification guard: `type/match`, `flow/branch`, empty `flow/case` |
| `conde` with `\| ...` | `flow/case` |
| `fresh (a, d):` | `match/fresh`; names must be fresh (not shadow a parameter or KHR var) |
| `name(args)` as a goal | `event/apply` of the relation `name`, or `event/send` of the custom event `name` |
| `log("text {v}")` | `debug/log` |
| `branch c` with `\| true \| false` | `flow/branch` |
| `while c:` | `flow/while` (body to `loopBody`, exit to `completed`) |
| `switch c` | `flow/switch` (integer case labels; each label once; `else` required, exactly once, last) |
| `var v = 40`, `v := e` | a custom variable, `variable/set`; each name is declared once |
| `delay s` | `flow/setDelay`; the goals after it run on `done` |
| `pointer type "/nodes/[n]/translation"`, and `:= e` after it | `pointer/get`, `pointer/set`; `[name]` is an int parameter, `{name}` a ref |
| `ref "/nodes/5"` | a `ref` value |
| `add(a, b)`, `lt(a, b)`, `select(c, a, b)`, `math/eq(a, b)`, `ref/eq(a, b)`, `f(socket: e)` | the pure operation of that name (category/name when two share it), its inputs in the specification's order or by socket; there are no infix operators |
| `e.socket` | one output of a multi-output operation, such as `extract2(v).0` |
| `math/switch(selection: s, default: d, 0: a, 1: b)` | `math/switch`, its cases the numbered sockets |
| `float3(-1.0, 1.0, 1.0)`, `-2` | an inline value of that type; a negative number |
| `let n = e` | names `e`'s node; every use shares it (top level, or within a block) |
| `sequence` with `\| goals \| goals` | `flow/sequence`; the goals after it follow the last arm |
| `[1, 2]`, `#'sym`, `[]` (constants) | an inline term value, `[[1, 2]]` and `["sym"]`; `[]` is the type-default |
| `pair(a, d)`, `[a, & d]`, lists holding variables | `type/tuple` |

## Known Implementations

- `hidama-logic-language/relations`: a compiler to a RISC-V guest that runs on FlowRV and godot-sandbox,
  with a reference interpreter.

## Resources

- Jason Hemann and Daniel P. Friedman, *µKanren: A Minimal Functional Core for Relational Programming*,
  Scheme and Functional Programming Workshop, 2013.
- William E. Byrd, *Relational Programming in miniKanren: Techniques, Applications, and Implementations*,
  PhD thesis, Indiana University, 2009 (tabling).
- `clojure.core.logic`, `tabled`.
