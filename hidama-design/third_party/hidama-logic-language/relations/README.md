# relations: KHR_interactivity on microKanren

A visual logic language: KHR_interactivity behavior graphs whose operations are microKanren goals, with the
`VSEKAI_interactivity_relations` extension for the five primitives KHR lacks (`event/apply`, `flow/case`, `type/match`, `match/fresh`, `type/tuple`) plus the empty list as the term type's type-default; a relation is a KHR custom event, and a constant term is an inline JSON value. The extension, in glTF extension form (Status: Draft), is [extension/VSEKAI_interactivity_relations](extension/VSEKAI_interactivity_relations/README.md).

The language is those six primitives with tabling, and its search is KanrenSlang (slang/). Everything else a
program does, it does with KHR_interactivity's operations, which vsrel's standard library provides:
std/interactivity.vsrel declares each pure operation, called by its name, and the word a program writes for each
statement, handler and prefixed value, and notes/khr-coverage.md lists every
operation of the specification with how vsrel writes it.
notes/level2-grouping.md parks the grouping families at level 2 of the growth frontier.

    compiler/   vsrel.cpp: the canonical shrubbery text (*.vsrel) to graph JSON;
                vkrc: graph JSON to goal bytecode, written into a copy of the guest ELF
    front/      yamlld_to_json: the derived YAML-LD form to and from JSON (lean-yaml-ld)
    slang/      KanrenSlang: the microKanren search (streams, delayed calls, tabling, the goal interpreter) written
                in Lean with LeanSlang; gen.sh emits it as Slang (runtime/kanren_search.slang, kept to be read)
                and compiles it to C++ with slangc (runtime/kanren_search.cpp)
    runtime/    vkr_runtime.cpp: the host of that kernel (loading, printing, KHR's event loop); a RV64 guest for
                FlowRV and godot-sandbox with no libc, or a native build
    tools/      vkr_flowrv: run a guest on FlowRV (hidama-flowrv); --ticks N gives a resident guest its ticks
    tests/      run_tests.sh: native against FlowRV, the expected answers, planted defects; witness/ (Lean) the
                plausible-witness-dag search
    feed/       vsrel_feed (Lean): runs std/shrubbery.vsrel's lexer and grouping in pieces, and their growth frontier
                (FLOWRV_INCLUDE, RVGCC and SLANG_INCLUDE, the Slang include directory for its C++ prelude)
    examples/   programs in shrubbery notation and the answers microKanren gives

## Plan

1. **Search in Lean -> Slang -> C++.** Done: streams, `mplus`/`bind`, delayed calls, tabling and the goal
   interpreter are `KanrenSlang` (slang/KanrenSlang/Search.lean), over buffers and explicit stacks since Slang has
   no recursion or heap. Its output was identical to the C++ runtime it replaced on every example, on ticks, on
   the planted builds and on long searches up to their memory and tabling limits.
2. **Raising, bidirectional.** `raise` (KHR to relations) is total: recognised fragments become relational
   operations, the rest stays as KHR nodes; `lower` (relations to KHR reference graphs) is total too. Laws, as
   tests: `raise(lower(P)) == P` structurally, and `lower(raise(K))` behaves as `K` (same logs, variables and
   effects). An optimiser raises an author's KHR graph into the relational graph and keeps the original as the
   compatibility profile's fallback. Order: our own reference graphs (exact), pure subgraphs re-evaluated on every
   access (tabled), `flow/switch` and `flow/branch` chains over constants (indexed facts), searches over a fixed
   space (with author hints).
3. **The whole KHR_interactivity surface, relational.** Every operation runs forwards exactly as KHR specifies and,
   where it has an inverse, backwards: given its output and some inputs, it yields the rest.

   | KHR family | Backwards |
   |---|---|
   | integer arithmetic (`add`, `sub`, `mul`, `div`, `rem`, `neg`, `abs`, `min`, `max`, `clamp`) | linear inversion when one operand is unbound; finite-domain constraints for the rest |
   | integer comparison and bitwise (`lt`, `le`, `gt`, `ge`, `and`, `or`, `xor`, `not`, shifts, `clz`, `popcnt`) | domain constraints; bitwise as per-bit relations |
   | float arithmetic, rounding (`floor`, `ceil`, `round`, `trunc`, `fract`) | interval constraints, answers as the sets of floats that round or compute to the output |
   | trigonometric, hyperbolic, exponential (`sin` ... `atanh`, `exp`, `log`, `pow`, `sqrt`) | principal inverse plus the periodic or sign families as further answers, within interval bounds |
   | vector, matrix, quaternion, swizzle, colour conversion | componentwise from the scalar relations; matrix inverse and decomposition where defined |
   | type conversion (`bool`, `int`, `float`) | the inverse conversion, failing where it is not exact |
   | constants, `math/eq`, `isNaN`, `isInf`, `select`, `switch` | already relational (unification, choice) |
   | `flow/*` (sequence, branch, switch, while, for, doN, multiGate, waitAll, throttle, delays) | goals; time-based ones run on the host's ticks |
   | `variable/get`, `pointer/get` | relations over the state |
   | `variable/set`, `pointer/set`, `pointer/interpolate`, animation, `debug/log`, `event/send` | effects: forwards only; a backwards query sees them as recorded facts |
   | `event/onStart`, `event/onTick`, `event/receive` | entries (queries) |
