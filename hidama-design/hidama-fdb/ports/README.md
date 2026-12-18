# ports — the interfaces

A port is an interface the domain owns. The domain is written against ports only; adapters
([`../adapters/`](../adapters/)) implement them. Driving (primary) ports are the surface the
outside calls in through; driven (secondary) ports are the surface the domain calls out
through. A port is a contract, so its authoritative form is the proved contract in
[`../domain/spec/`](../domain/spec/) rather than a separate stub.

## Driving ports (primary) — the query/commit/check surface

The domain offers one relational-logic surface. Every call is one strict-serializable
FoundationDB transaction.

| Port | Shape | Contract |
| --- | --- | --- |
| `query` | goal-directed relational logic (Datalog / miniKanren), least fixpoint, continuations | the engine over `domain/spec` relations and the ETNF model (`Hidama/EntityEtnf.lean`, `Hidama/Tuple.lean`) |
| `commit` | guarded write — lands iff the writer holds the authority relation, referee inside the commit | `Hidama/CommitTxn.lean`, `Hidama/Authority.lean` |
| `check` | REBAC `check(subject, relation, object)` — union / intersection / exclusion / tuple-to-userset, Zanzibar-style bounded walk | `Hidama/Authority.lean`, `Hidama/Zone.lean`, `Hidama/Macaroon.lean`, `Hidama/Transfer.lean` |

## Driven ports (secondary) — what the domain needs

| Port | Shape | Contract |
| --- | --- | --- |
| `storage` | ordered keys, strict-serializable txns, `get` / `set` / `clear` / `getRange` streaming modes, parallel futures, atomic mutations, 5 s / 10 MB + continuations | `Hidama/Storage.lean` (the port), `Hidama/Mem.lean` (reference in-memory model honouring it) |
| `transport` | the edge datagram / stream carrying requests and the AOI state-feed | modelled by the EntityPacket wire contract `Hidama/EntityPacket.lean` |
| `principal` / identity | the authenticated subject a `check` is evaluated for | arrives through an adapter; the subject feeds `Hidama/Authority.lean` |

Adapters for these ports, and the `spike/` experiments behind each, are in
[`../docs/design/hexagonal-architecture.md`](../docs/design/hexagonal-architecture.md).
