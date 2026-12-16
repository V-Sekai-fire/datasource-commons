# The logic API over HTTP/3, version 1

> Part of the [hidama design](../hidama-design.md). The API a client such as the Ecto adapter
> (`adapters/driver`, `Hidama.EctoAdapter`) uses to read and write the relational store
> ([`RelationalStore.lean`](../../domain/spec/Hidama/RelationalStore.lean)) through the server's
> microKanren evaluator (V-Sekai-fire/hidama-netphysd#57). Tracking issue:
> V-Sekai-fire/hidama-netphysd#59. Golden vectors:
> [`corpus/wire-v1.txt`](../../domain/spec/corpus/wire-v1.txt).

There is no SQL and no FDB client in the BEAM. A client sends goals and facts. The server evaluates
the goals against the store in one FDB transaction and commits the facts in one FDB transaction.

## The model: microKanren relations

The store is a set of microKanren relations, not a set of tables.

- **Facts** are the rows of catalogued relations: tuple-encoded keys and values, as
  `RelationalStore.lean` lays them out. How a client splits its records into these base relations is
  the client's choice. The Ecto adapter keeps each schema's base facts in ETNF
  ([`ecto-adapter-layout.md`](ecto-adapter-layout.md)).
- **Rules** are derived relations, defined by microKanren goals over facts and other rules. A rule
  may be recursive, as `member` and `can_read` are in spike 5021. Rules are data: rows of the pinned
  `rule` relation, committed like any other fact. Neither the server nor a client has code for a
  particular rule.
- **A query is a goal**, run against facts and rules alike: `conj`, `disj`, `fresh` and `==`, with
  `relation` naming a fact relation or a rule. A join is a variable shared by two `relation` goals.
  Answers stream in the kernel's pinned order, bounded by fuel, and page with a continuation.
- **A commit** asserts and retracts facts and rules in one atomic transaction.

Everything Ecto needs is a goal, because microKanren is Turing complete; nothing is reduced on the
client or in the stub (the one-engine rule):

- **limit and offset** are `run n`: the query options `take` and `drop` cut the answer stream, and the
  continuation resumes it.
- **order_by** on a key column is the store's key order, since a relation goal reads in key order.
  Any other order is a sort relation written in microKanren and committed as rules.
- **Aggregates and `group_by`** are fold relations over a list. The list of all answers of a goal
  comes from the one collecting primitive, `collect` (below).
- **Arithmetic** is relations over tuple-encoded integers. See [Beyond the four primitives](#beyond-the-four-primitives)
  for the two native operations this document proposes, and why.

## Session and streams

- **Transport.** WebTransport over HTTP/3 (draft-ietf-webtrans-http3). The client sends an extended
  CONNECT to path `/hidama/v1` and offers the subprotocol `hidama.v1` in `WT-Available-Protocols`.
  The server refuses a session that does not offer `hidama.v1`.
- **One bidirectional stream per request.** The client opens a stream, writes one request frame,
  and sends FIN. The server writes zero or more `answers` frames and then one terminal frame, and
  sends FIN. Requests on separate streams are independent, so a slow query does not block another
  request (no head-of-line blocking).
- **TLS.** The client verifies the server's certificate. A client never turns verification off by
  default.
- **Datagrams** are not used by version 1.

## Frames

A frame is a 4-byte big-endian length `n` (`n ≤ 16 MiB`), then `n` bytes that are one FDB tuple,
packed as [`Tuple.lean`](../../domain/spec/Hidama/Tuple.lean) packs it. QUIC delivers a stream in
chunks of any size, and a packed tuple does not mark its own end, so the length prefix is required.
A frame whose bytes do not unpack is `malformed`.

So every atom on the wire is a tuple element with the store's encoding, and the store's corpora
(`store-tuple-v1.txt`, `store-rows-v1.txt`) apply to the wire unchanged. The element families are the
store's: bytes, string, nested tuple, integer (±(2^64 − 1)), double, boolean. There is no null:
an absent attribute is an absent row (see `RelationalStore.lean`).

## Terms

A term is a nested tuple with a tag, so a variable, an atom and a pair cannot be mistaken for one
another, and a store column of the nested family (the `schema` row's `key_columns`) stays an atom.

| Term | Tuple | Meaning |
|------|-------|---------|
| atom | `(0, e)` | the one element `e`; atoms are equal when their packed bytes are equal |
| variable | `(1, n)` | the logic variable at de Bruijn level `n` |
| pair | `(2, car, cdr)` | a cons of two terms |

A list of terms (key columns, value columns, a projection) is a nested tuple of terms.

Variables are numbered by **de Bruijn level**. A query declares `v` variables, levels `0 … v − 1`
(the outermost `call/fresh`). A `fresh k` goal entered at depth `d` binds levels `d … d + k − 1`
inside its body. A variable at a level not in scope is `malformed`.

Note for V-Sekai-fire/hidama-netphysd#57: the issue writes a pair as a nested tuple (`0x05`). On the
wire a pair carries tag 2 instead, because an atom may itself be a nested tuple. The kernel can keep
its own representation; this tagging is the wire's.

## Goals

A goal is a nested tuple whose first element is a string tag.

| Goal | Tuple | Meaning |
|------|-------|---------|
| unify | `("==", t, u)` | microKanren `==` |
| fresh | `("fresh", k, g)` | `call/fresh` `k` times around `g` |
| conjunction | `("conj", g …)` | `bind`, left to right; `("conj")` succeeds once |
| disjunction | `("disj", g …)` | interleaving `mplus`, right-associated; `("disj")` fails |
| relation | `("relation", r, keys, values)` | the rows of relation `r` in the request's space whose key columns unify with `keys` and value columns with `values` |
| negation | `("not", g)` | succeeds once, binding nothing, when `g` has no answer under the current substitution |
| comparison | `("compare", op, t, u)` | `op` is `"<"`, `"<="`, `">"`, `">="` or `"!="`; `t` and `u` must be ground, and compare in tuple order (by packed bytes) |
| collect | `("collect", k, template, g, list)` | with `k` fresh variables in scope of `template` and `g` (not of `list`), `list` unifies with the list (pairs ending in the atom `()`) of `template` walked under each answer of `g`, in answer order; nothing `g` binds escapes |

- **Suspensions** are at `relation` and `fresh`: evaluating either returns an immature stream.
  Forcing one suspension costs one unit of fuel, as #57 specifies. Because `mplus` swaps when its
  first stream is immature, `("disj", ("relation", …), ("==", …))` yields the unification's answer
  first. The answer order is the interleaving order and is pinned by the kernel.
- **A relation goal reads in key order.** The server turns the longest ground prefix of `keys` into
  one FDB range read of `(space, r, prefix…)`, so a bound key is a point or prefix read, never a full
  scan. A row matches only if its value has as many columns as `values`.
- **Negation is stratified.** A `not` sees the store, never an answer of the query it is in. Its body
  may bind only its own `fresh` variables.
- **A relation goal on a rule is tabled** (below): it answers the relation's stored facts and every
  answer its clauses derive, each once, in tuple order.
- Unknown tags answer `unsupported` with the tag.

### Rules

The pinned relation `rule` (id −1, its `schema` row in space 0 like every negative id) holds the
clauses of every derived relation of a space: key `(relation, clause)`, value
`(variables, head, body)`. `head` is a nested tuple of terms, one per key and value column of the
derived relation (which has its own `schema` row); `body` is a goal. Both are written at depth 0, and
the clause has `variables` fresh variables. Calling `("relation", r, keys, values)` on a derived
relation runs, per clause, `fresh variables` around `("conj", ("==", head, keys ++ values), body)`.
A clause whose head or body does not parse at that depth is refused at commit as `nonconforming`.

**Rows are the source; queries run the compiled form** (owner decision, 2026-12-06). The rule rows
are the source of truth, one row per clause, and a client reads and writes only them. When a commit
changes a space's rule rows, the server compiles that space's rule set into a resolved program
(kind 1 in [`one-engine.md`](one-engine.md)): clauses decoded once, constants interned, variables
numbered into slots, relations resolved to indices. The program is a content-addressed blob,
catalogued by a `program` row and cached under the SHA-512/256 hash of the rule rows in key order, so
a rule set that comes back to an earlier state reuses its program. Compiling is part of the commit:
a commit whose rule set does not compile is refused, and every query runs the program of the rule
set at its read version. Compiling changes speed, never answers; the answers are those of the rows
read as written here.

The stub does not compile. It reads and parses a relation's rule rows at each call, which is the
same answers with a cache that always misses.

### Tabling

Every relation that has clauses is **tabled** (owner decision, 2026-12-06). A tabled relation
memoises its answers, so left recursion and cyclic facts terminate. Spike 5021's
`member(U, G) :- member(U, G2), subgroup(G2, G)` runs as written over a cyclic subgroup graph, and
the answers are the least fixpoint, the same as `RelEngine.lean`'s bottom-up saturation.

- **Call variant.** A call is identified by its relation and its arguments, walked under the current
  substitution and with unbound variables renamed in order of first appearance (the reified form).
  Two calls that differ only in variable names share one table.
- **Answer table.** Each variant has a set of answers: its arguments, which must be ground. A clause
  that derives a non-ground answer ends the query in `instantiation`.
- **Saturation.** The first call of a variant in a stratum leads it. The leader evaluates the facts and
  every clause of every variant in progress in the stratum, again and again, until no table gains an
  answer and no new variant appears. A recursive call to a variant in progress answers from that
  variant's table as it stands. Saturation is monotone, so a finite answer set completes.
- **Completion.** When a pass adds nothing, every variant in progress in the stratum is complete. A
  later call of a complete variant answers from its table without evaluating anything.
- **Answer order.** A tabled call answers in tuple order of its argument tuple (the packed bytes),
  whatever the derivation order. This is pinned, and it is the key order a materialised view of the
  relation would have.
- **Fuel.** Saturation forces suspensions like any evaluation, and each costs one unit of the query's
  fuel. An answer set that does not stay finite (a rule that builds ever longer pairs) ends in
  `fuel_exhausted`.
- **Strata.** The body of a `not` or a `collect` is its own stratum, because each needs a complete
  answer set. A call there that reaches a variant still in progress in an outer stratum is recursion
  through negation or aggregation, and the query ends in `unstratified`.
- A relation without clauses is not tabled: a relation goal on it is one range read, in key order.

### Beyond the four primitives

The kernel is `==`, `fresh`, `conj` and `disj`. This version adds four more goals, each irreducible:

| Goal | Why it cannot be a rule |
|------|-------------------------|
| `relation` | the only way a goal reaches the store |
| `not` | stratified negation as failure; needed for absent facts, and `RelEngine.lean` already has it |
| `collect` | **the one collecting primitive.** No goal of the four can turn a whole answer stream into one term (findall/bagof). It is sound only on a finite stream: a stream that is not finished when the fuel runs out ends the query in `fuel_exhausted`, never in a partial list. The list is in the pinned answer order. Flagged for V-Sekai-fire/hidama-netphysd#57, so the Lean kernel spec adds the same primitive. `RelEngine.lean`'s `agg_count` fold builtin becomes a rule: `collect`, then a fold relation over the list. |
| `compare` | atoms are opaque packed elements, so no relation of the four can order two of them; tuple order is FDB's byte order. **Proposed** native comparison, for the owner to confirm. |

Proposed and **not** in version 1, for the owner: `("add", a, b, c)`, `c = a + b` on integers with at
least two arguments ground. Integers are opaque atoms, so addition as rules would need every
integer rewritten as a list of bits (the Kiselyov numerals), which the tuple-encoded store does not
hold. `count`, `sum` and `avg` over a collected list need it.

## Requests

### query

`("query", 1, space, v, goal, projection, options)`

The server evaluates `goal` with `v` fresh variables at one read version, and sends the
`projection` of each answer, reified. Options are a nested tuple of `(name, value)` pairs:

| Option | Default | Meaning |
|--------|---------|---------|
| `("limit", n)` | server's | page size: at most `n` answers in this response; more answers end with `more` |
| `("drop", n)` | 0 | skip the first `n` answers of the goal (Ecto `offset`) |
| `("take", n)` | all | stop after `n` answers in all, across pages (Ecto `limit`, microKanren `run n`) |
| `("fuel", n)` | server's | fuel budget; out of fuel is `fuel_exhausted` |
| `("read_version", rv)` | latest | read the store as of `rv` (FDB `setReadVersion`) |

**Reification.** An answer is a nested tuple of terms, one per projection term, with every bound
variable replaced by its value. A variable left unbound is reified as `(1, k)`, where `k` numbers the
unbound variables of that answer in order of first appearance (microKanren's `_.k`). The Ecto adapter
reads an unbound projected variable as `nil`.

### resume

`("resume", 1, continuation)`

The continuation is the one a `more` frame carried. In version 1 it is
`(query, read_version, sent)`: the original query tuple, the read version of its first page, and the
number of answers already sent. The server evaluates the query again at that read version and skips
`drop + sent` answers. A page ends with `more` only when another answer exists and `take` is not
reached. This is correct because the answer order is pinned, and it keeps the server stateless.
FDB keeps a read version for about 5 s, so a page later than that answers `transaction_too_old`, and
the client restarts the query. A query whose page would pass FDB's 5 s or 10 MB transaction limits
ends its page early with `more`; it never runs one transaction past them.

### commit

`("commit", 1, space, v, options, checks, operations)`

One commit is one FDB transaction. Options: `("read_version", rv)` (default: the transaction's own).

**Checks** run first, inside the transaction, in order. Each is `(kind, goal)`, evaluated with no
variables in scope (so the goal starts with its own `fresh`):

| Kind | Fails when | Use |
|------|-----------|-----|
| `"none"` | the goal has an answer | unique constraint, insert of an existing key |
| `"some"` | the goal has no answer | foreign key, update or delete of a row that must exist |
| `"reads"` | never fails itself | read-conflict ranges only |

The ranges every check reads become the transaction's read-conflict ranges, evaluated at
`read_version`. So a commit whose read version is older than another commit that wrote one of those
keys fails with `conflict`, as FDB's `not_committed` (1020) does. This is how a client transaction
that read at `rv` (a `done` frame names it) commits serializably later.

**Operations** run in order after the checks pass. `v` declares the variables that `allocate` binds;
every other term in an operation must be ground.

| Operation | Tuple | Effect |
|-----------|-------|--------|
| assert | `("assert", r, keys, values)` | sets the row `(space, r, keys…)` to `(version, values…)`, where `version` is `r`'s latest catalogued version |
| retract | `("retract", r, keys)` | clears that row |
| retract prefix | `("retract_prefix", r, prefix)` | clears every row of `r` whose key starts with `prefix` (one FDB range clear) |
| allocate | `("allocate", n, r)` | binds level `n` to one more than the largest integer first key column of `r` (1 when `r` is empty) |

Rows of relation 0 are `schema` rows, so a relation is created by a commit, and the server applies
`Catalog.add` from `RelationalStore.lean` to it. A `schema` row cannot be retracted in version 1.
An `allocate` reads the end of `r`, so two commits that allocate in one relation conflict; this is
serial by design until a measured need says otherwise.

### subscribe

Reserved for a later step (the hidama server's tier-1 API). Version 1 answers `unsupported`.

## Responses

| Frame | Terminal | Meaning |
|-------|----------|---------|
| `("answers", (answer …))` | no | a batch of reified answers |
| `("more", continuation)` | yes | the page is full; send `resume` |
| `("done", read_version)` | yes | no more answers; the read version the query read at |
| `("committed", version, (value …))` | yes | the commit version, and each `allocate`'s value in operation order |
| `("error", code, (detail …))` | yes | the request failed; a commit wrote nothing |

## Errors

| Code | Detail | Cause |
|------|--------|-------|
| `malformed` | | a frame that does not unpack, or a tuple that is not a request |
| `unsupported_version` | the versions the server speaks | the request's version is unknown |
| `unsupported` | the tag | a request kind, goal, check or operation the server does not have |
| `unknown_relation` | `r` | no `schema` row catalogues `r` in this space |
| `nonconforming` | `r` | an asserted row does not fit its relation's layout |
| `catalog_refused` | `r`, version | a `schema` row that `Catalog.add` refuses, or a retracted `schema` row |
| `instantiation` | | a comparison of a variable, or an operation term that is not ground |
| `fuel_exhausted` | | the fuel ran out |
| `unstratified` | | a `not` or `collect` reaches a tabled call still in progress outside it |
| `check_failed` | the check's index | a `none` check with an answer, or a `some` check without one |
| `conflict` | | FDB `not_committed` (1020): a read-conflict range was written after the read version |
| `transaction_too_old` | | FDB `transaction_too_old` (1007): the read version is gone |
| `too_large` | | FDB `transaction_too_large` (2101) |

## Golden vectors

[`corpus/wire-v1.txt`](../../domain/spec/corpus/wire-v1.txt) is generated by `lake exe wire-corpus`
from [`Hidama/WireCases.lean`](../../domain/spec/Hidama/WireCases.lean), and CI fails if the
committed file differs. Every byte comes from the spec's `pack`. The responses to `query` and
`resume` are computed: [`Hidama/Kanren.lean`](../../domain/spec/Hidama/Kanren.lean) is the microKanren
kernel (V-Sekai-fire/hidama-netphysd#57), over an abstract range read, and `Hidama/WireReplay.lean`
runs it on the rows the earlier commits wrote. A commit's response is written by hand, because a
commit is the store's. A server reproduces the computed responses: that is the differential. Versions in the vectors are those of a fresh store: version 0 after `reset`, and each
commit adds one. A server on FDB is checked with versions masked.

## Not in this contract

How Ecto tables map onto base relations is the adapter's choice, documented in
[`ecto-adapter-layout.md`](ecto-adapter-layout.md): ETNF (Darwen, Date and Fagin 2012), the
owner's decision of 2026-12-05. It decides the shape the `weft_fdb` SQLite data is migrated into.
