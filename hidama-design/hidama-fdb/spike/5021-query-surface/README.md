# RFD66606-5021 — the REBAC check as a recursive query (the query surface is logic, not code)

Spike for Plan E (the relational-logic engine; the fork `V-Sekai-fire/datasource-foundationdb` +
[`docs/design/stored-procs-under-flow-engine.md`](../../docs/design/stored-procs-under-flow-engine.md)).
It carries the engine's "a relational database *is* a logic engine; the query surface is relational
logic" claim onto the one check the store exists to make: the Zanzibar-style REBAC authority decision
(RFD66606-2200) is **a recursive query evaluated by RelEngine over data**, not a hand-written C++
traversal.

Where 5014 proved authority-as-REBAC-relations never forks and 5019 proved the physical layout is
data, this spike proves the **decision procedure** is data too: the host seeds the membership /
subgroup / grant **facts** and the rules

    member(U, G)    :- member(U, G2), subgroup(G2, G)
    can_read(U, O)  :- member(U, G), grant(G, O)

as rows, over a **cyclic** subgroup graph, and the guest issues `can_read` checks as queries. The
engine returns the allow/deny verdict; no REBAC-specific code path exists.

## What it proves
- [x] The REBAC check is `can_read(U, O)` — a query over `member` / `subgroup` / `grant`, pure data.
- [x] RelEngine evaluates **recursive, multi-valued** rules: transitive `member` through `subgroup`
  resolves to the full fixpoint, not a single-hop lookup.
- [x] A **cyclic** subgroup graph **terminates** (seen-set fixpoint), so a malformed or adversarial
  relation graph cannot wedge the evaluator.
- [x] The allow verdicts and the deny verdicts both hold against the seeded fixture.
- [x] The whole check runs inside the simulated `fdbserver` on the real transaction path — the
  substrate is FDB `get`/`set`/`getRange`, not a `std::map`.

## The proof
The fork workload `FlowRVStore` loads the RISC-V guest `rebac_check_guest.elf`, which issues the checks
and reports pass iff transitive membership terminates and every verdict holds. Driven by
[`FlowRVStoreRebac.toml`](https://github.com/V-Sekai-fire/datasource-foundationdb/blob/main/fdbserver/workloads/FlowRVStoreRebac.toml)
under simulation:

    fdbserver -r simulation -f fdbserver/workloads/FlowRVStoreRebac.toml -s <seed> -b on

The engine changes land on the fork in `fdbserver/workloads/RelEngine.{h,cpp}` (recursive, multi-valued
evaluation) and `fdbserver/workloads/FlowRVStore.cpp`; the fixture + guest are
`guests/rebac_check_guest.c`. A `.#fdbserver` flake output builds the simulation binary for the gate.

## Determinism
The BUGGIFY bar (Plan E / 5011 / 5014): **fork-free + double-run bit-identical Unseed** across several
seeds. The query evaluation is pure (seen-set fixpoint over key-ordered `getRange`, no float / wall
clock / RNG), and the query-path transaction ops retry transient errors in an `onError` loop so an
injected fault re-runs rather than forks. The gate passes.
