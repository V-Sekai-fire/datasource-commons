# RFD66606-5019 — storage schema as logic (the physical layout is data, not code)

Spike for Plan E (the relational-logic engine; the fork `V-Sekai-fire/datasource-foundationdb` +
[`docs/design/stored-procs-under-flow-engine.md`](../../docs/design/stored-procs-under-flow-engine.md)).
It pushes the engine's "one host-call catalog, two lowerings" one level deeper: not only are IDB **rules**
data and EDB **facts** data — the **physical storage schema** of every relation (which columns are the
key, which are the value, the key/tuple encoding and index layout) is **also data**, a `schema` relation.
The only C++ the storage layer keeps is an untyped byte key-value primitive (FDB `get`/`set`/`getRange`),
one generic schema-driven tuple codec, and **one bootstrap**: the meta-schema — the schema of the
`schema` relation itself, the catalog root.

Motivation: the engine as built (Plan E Stages 0–1 on the fork) still hardcodes keyspaces in C++
(`("edb",mime,arg)`, `("rule",ctype,id)`, a fixed `tupleN` shape). The user's directive — *"storage uses
the logic language ... also the physical schema"* — requires those to become data too. This spike proves
that is sound before the engine is reworked.

## What it proves
- [x] A relation's layout is a row in `schema(rel, arity, keyCols, valCols)` — pure data.
- [x] One generic encode/decode + one byte-KV serve **every** relation; no relation-specific C++.
- [x] Three relations of **different physical shape** — `mime` (1 key col), `holds` (2 key cols),
  `asset` (2 value cols) — are stored + queried with zero per-relation code. Adding one needs only a
  new `schema` row, nothing compiled.
- [x] The `schema` relation is self-describing — readable as data through the meta-schema.
- [x] Exactly **one** irreducible hardcoded thing remains: the meta-schema bootstrap (as any database's
  system-catalog root is). Everything above it — including each relation's key layout — is logic/data.

## The proof
[`schema_as_logic_spike.cpp`](schema_as_logic_spike.cpp) — standalone:

    g++ -std=c++20 schema_as_logic_spike.cpp -o spike && ./spike
    # SPIKE PASS (4 checks): three relations of different physical shape ... layout is data ...

The byte-KV is a `std::map` (ordered = key-ordered range, deterministic); the production substrate is FDB
`getRange`. No float / wall-clock / RNG — the codec is pure.

## Determinism
Preserved: the byte-KV is key-ordered and the codec is pure, so under Sim2 the `getRange` over the
`schema` and data relations is deterministic and the schema-driven path replays bit-identically — the
Plan E / 5011 / 5014 double-run bar.

## How it changes the engine
Today `RelEngine` hardcodes the keyspaces above. Schema-as-logic replaces them with a `schema` relation +
the schema-driven codec: the storage layout itself becomes a stored relation, read through the one
meta-schema. Folding this into `RelEngine` on the fork — reworking the Stage-0/1 keyspaces to be
schema-driven and re-gating under BUGGIFY — is the production step this spike de-risks.

## Next step (queued)
Grounded in [`docs/RFD.md`](../../docs/RFD.md) §"API principle": *"The schema/key/index surface is typed
and declarative — relations with typed attributes; PK + secondary indexes by composable key expressions;
the minimal encoding and tuple keys are derived, not hand-written (raw bit-packing hidden). Lean's types
make illegal schemas unrepresentable."* This spike proves only the **derived-not-hand-written** half with
a flat `schema(rel, arity, keyCols, valCols)`. The queued follow-on grows it to the RFD's full surface,
then folds it into `RelEngine`:

1. **Typed attributes** — relations carry attribute *types*, not just column indices; the codec derives
   the minimal per-type encoding (the RFD's "raw bit-packing hidden"), replacing the one length-prefixed
   byte codec.
2. **Composable key expressions + secondary indexes** — PK and secondary (value/unique) indexes declared
   as key expressions over attributes; index rows maintained in the writer's transaction (the RFD's
   incremental view maintenance, "consistent like secondary indexes").
3. **Lean-typed schema** — the schema relation's own Lean types make illegal schemas unrepresentable
   (RFD), with the Lean spec as the offline differential oracle (never in the runtime path).
4. **Fold into `RelEngine`** on `V-Sekai-fire/datasource-foundationdb`: replace the hardcoded
   `("edb",…)` / `("rule",…)` / fixed-tuple shapes with the `schema`-driven codec, re-gated under BUGGIFY
   (fork-free + double-run bit-identical). Stays on the deterministic FlowRV substrate, not libriscv.

This is Plan E's path to the RFD's declarative schema surface. A follow-on spike serial should be opened
for step 1–3 (the typed/indexed surface) before the step-4 engine fold.

## Status — PROVEN (standalone), not yet folded into the engine
The concept passes standalone (`SPIKE PASS`, 4 checks). The engine fold + the typed/indexed extension
above are queued, not built.
