# hidama: a strong-consistency relational-logic store on FoundationDB

hidama (火玉, a fireball) is a strong-consistency relational-logic store on FoundationDB for an
OLTP MMORPG. It gives the relational model many-writer scale on one logical database, 400K
single-row commits per second with no primary and no write batching, and runs its engine under
FoundationDB's deterministic simulator so its own concurrency is reproducible from a seed.

This document is the design of record. The RFD register entry RFD66606-2503 in
`V-Sekai-fire/rfds` points here and does not copy it. The repository layout that carries this
design — the pure core, the ports it owns, and the adapters — is
[`docs/design/hexagonal-architecture.md`](design/hexagonal-architecture.md).

## Status and provenance

- The prototype was called record-fdb. The name collided with Apple's FoundationDB Record Layer,
  whose pattern hidama reuses without its product, so it is renamed hidama.
- This design consolidates the pre-pivot design (now split under [`docs/design/`](design/)) with the
  Flow-core engine decision. That engine ADR is **consolidated
  into this document** — the "Resolved architecture" section below; where the
  pre-pivot design and the Flow-core decision disagree, the Flow-core decision wins.
- The superseded parts of the pre-pivot design are the Lean engine over `libfdb_c`, the Lean C ABI,
  the Rust HTTP/3 RPC, and the plan to port libriscv into Lean. A later design pass,
  recorded below, resolves the stored-procedure question and reverses the libriscv-into-Lean plan.

## Resolved architecture (2026-11-29, spikes RFD66606-5002..5010)

A design pass this session, backed by the spikes in `spike/` and the logbook, resolves how guests,
zones and authority fit together. It supersedes the "game-sim-as-stored-proc runs server-side in a
vendored libriscv VM" framing below.

- **One guest substrate (RISC-V), two hosts.** Guest logic is a RISC-V ELF (built at double, per
  the rfds). It runs in one of two hosts: **hidama** runs *authoritative* zone guests as a **RISC-V
  interpreter written as a Flow `ACTOR`** (RFD66606-5010) — an ECALL is a `wait()`, so the guest
  suspend/resume that was risk R1 is trivial, and the VM is Sim2-deterministic by construction; and
  **clients** run guests on the **libriscv JIT in godot-sandbox** for speed.
- **Personas are clients, not stored procedures.** Players, NPCs and agents run the Godot engine
  (with their godot-sandbox guests) client-side. hidama does not host them. The heavy/ML guests
  (SAM2, mujoco, …) are client-side or dirty-tier, never a server stored proc.
- **Two guest classes, after Erlang's NIFs.** *Well-behaved* guests run on the reactor,
  instruction-metered, suspend at host-calls, deterministic (the authoritative zone tick). *Dirty*
  guests run off-reactor (thread pool), non-deterministic, their result committed as an idempotent
  versionstamped durable event and consumed via prediction + reconciliation (reload-to-cache on
  recovery, never replay-to-apply) — so they need no determinism guarantee.
- **The zone relay only routes** (RFD66606-2493): trustless plain C, no engine, holds no key, can
  drop or delay but cannot forge. It carries frames between owners; it does not simulate or judge.
- **Ownership and authority are distinct REBAC relations** (RFD66606-2200), not a server role. A
  write lands iff the writer holds the *authority* relation over the object, checked inside the
  strict-serializable commit — the **store is the referee** (constraint-authoritative), not a server
  sim. The zone-authority lease (RFD66606-5008) is an authority relation.
- **Minimise non-sandbox Flow.** The only new native Flow is the interpreter, the emitter-generated
  host-call shim, and the relay. Zone logic, ownership/authority policy (REBAC tuples + checks) and
  personas live under the sandbox or as data in the store.
- **Determinism, scoped.** hidama's Flow interpreter is deterministic by Sim2 (5010); where a guest
  runs on the JIT and feeds durable state, pin the toolchain / `-ffp-contract=off` (5009); dirty
  guests need no determinism (their output is data). Integer/fixed-point is bit-deterministic
  (5004); soft-float is the deterministic fallback with no runtime constraint (5004).
- **Engine-level rewrites** (if ever): Lean4 + shader-slang.

The sections below describe the pre-resolution design; read them through this lens — in particular,
"Stored procedures and the game-sim under Flow" is the authoritative-zone *well-behaved* case, now
hosted by the Flow RISC-V interpreter rather than vendored libriscv.

## The relational contract on FoundationDB

The contract is the relational model, not a product. Relations hold sets of tuples under their
keys, so the store keeps no duplicate tuples and no bag semantics. An attribute that may be absent
lives in its own satellite relation keyed by the entity key, in the 6NF style, so a missing value
is the absence of a tuple and never a null. ETNF decomposition keeps each relation irreducible.
This is the ETNF and 6NF model the hermes tooling already uses, now over FoundationDB in place of
SQLite. No SQL dialect is required.

The store follows the Record Layer pattern, reimplemented in our stack and not taken from the Java
code:

- Each relation and each logical database is a contiguous FoundationDB key prefix under the tuple
  layer. One logical database is one prefix, and many coexist.
- Tuples sit under a clustered primary-key index. A value larger than FoundationDB's 100 KB value
  limit is split across contiguous keys, inside the 10 KB key and 10 MB transaction limits.
- Secondary indexes commit in the same transaction as the tuple, so an index always agrees with
  its relation. A new index starts write-only and is backfilled online across chunked transactions.
- A relational query planner works over the indexes, with sorts only when an index supports the
  order.
- Continuations hand an opaque cursor position back to the stateless caller, so a long scan stays
  inside the 5 s and 10 MB transaction envelope and any instance can resume it.
- Hot same-key aggregates such as counters and currency use FoundationDB atomic mutations, which
  are conflict-free and avoid an OCC retry.
- Schema and index metadata live in their own relations, shared and cached aggressively in each
  instance.

## The query surface is relational logic

A relational database is a logic engine, and the query surface is relational logic in the Datalog
and miniKanren lineage rather than a query language. Ground facts are the tuples in relations, and
rules are the queries, views and policies, answered by inference. The surface is composable typed
relational operators plus safe recursive rules under a least fixpoint, so relational algebra is its
non-recursive fragment. It is relationally pure, with sets and not bags and with absent facts in
place of nulls, and it embeds in the host language with no parser.

Evaluation is goal-directed, following the Amazon and miniKanren lesson on scale. A point query or
a REBAC check runs top-down from the query's bindings, or through magic-sets over a bottom-up pass,
so it touches only the facts reachable from the query constants through index lookups. A check
walks edges from the subject or object through reverse indexes at bounded depth, in the Zanzibar
style, and never runs a full least fixpoint. Derived and materialized relations are kept fresh by
semi-naive delta maintenance applied in the writer's transaction, so they stay consistent like
secondary indexes. Recursion is stratified, and a search or fixpoint stays within the 5 s and 10 MB
envelope through continuations.

## REBAC in the store

Access control is relationship-based and relational by nature, so it lives in the store rather than
beside it. A relationship tuple (object, relation, subject) is an ETNF relation, stored and indexed
like any other, with a reverse index from subject to objects.

A check(subject, relation, object) evaluates union, intersection, exclusion and tuple-to-userset
through the same relational-logic engine, where tuple-to-userset is a recursive join over the
relationship relations. Every check runs in a strict-serializable FoundationDB transaction, so it
reflects every prior committed write and needs no zookie or snapshot token and has no new-enemy
staleness. The model is formalized in Lean, reusing the stack's REBAC types and theorems for check
soundness, monotonicity and satellite-modelled optional edges. A policy port gates store operations
by a check before a read or a write, while the principal arrives through an adapter.

## The record encoding

With the catalog as the shared model held by encoder and decoder, a stored tuple carries only its
residual information given the schema, which is the per-tuple entropy. The store encodes to that
bound under one hard constraint, random-access single-row update, so it reaches the per-tuple
optimum and not a cross-row block compression.

- Zero metadata within a catalog version: no field names, type tags or field count in the value,
  all positional from the heading. A catalog-version tag is carried once per subspace and amortized.
- Per-attribute minimum: a bool is 1 bit, a domain of N values is the ceiling of log2 N bits, a
  bounded integer is the ceiling of log2 of its range, an unbounded integer is a varint, and a
  variable-length value is a minimal length code plus its payload. The value is bit-packed and
  byte-aligned once at the end.
- Toward entropy: where the catalog statistics show a skewed domain, optional per-attribute
  dictionary or range coding reaches the attribute entropy below log2 of the domain size.
- Nulls are free: a 6NF satellite means an absent optional attribute is no key and zero bits.
- Keys are exempt: primary and index keys use the order-preserving tuple layer, which carries type
  tags and escaping, and stays outside the value's minimality claim.

A Lean spec carries a catalog-relative round-trip, a size bound, and a no-redundancy control that
rejects an encoder emitting a type tag or a null sentinel. Protobuf is a delivery format only and
never the stored form.

## 400K commits on one logical database

A single-row write to a distinct key does not conflict, so concurrent writers to one store scale
with FoundationDB's commit pipeline and not a primary. FoundationDB reaches 4M writes per second on
13 nodes, strictly serializable. A single-row commit costs about two FoundationDB operations,
read-version and commit, so 400K per second is about 0.8M operations per second, near 20 percent of
a 13-node cluster, and the flagship event's commit rate stays inside one cluster. This is
per-commit throughput, one transaction per row, and needs FoundationDB tuned with many commit
proxies and a scaled GRV path, so it is not the batched-operations figure.

Many stateless instances issue those commits in parallel and FoundationDB serializes them, so
throughput grows by adding instances up to the pipeline bound. Only genuine same-key contention is
OCC-bound, and that data uses atomic mutations instead. Distinct-key OLTP per player or per entity
never contends, so the keys avoid monotonic patterns that hotspot one storage team: the positional /
Morton (Z-order) keyspace spreads single-row commits across shards while preserving AOI locality (a
random or hashed primary key would scatter it and defeat range reads) and keeps each authority
decision a single key so contention serializes rather than forks, sharded hot counters, atomic
operations in place of read-modify-write, and batched GRV. This positional-keyspace design is the
lever that moves the sequencer/hot-key commit wall, since multi-datacenter is a non-goal. It stays one
logical database under one subspace, so the application sees a single relational store.

## Efficiency: round-trips, not bytes

By the canonical latency numbers, a main-memory reference is about 100 ns and an intra-datacenter
round trip is about 500 microseconds, so a round trip dominates a memory reference by about 5000
times. A FoundationDB operation is at least one round trip, so efficiency is the count of round
trips and overlapping them, with byte count a distant second.

- Parallel futures, not serial reads: within a transaction the evaluator issues reads concurrently
  through the FoundationDB futures pipeline, so N lookups cost about one round trip of latency. A
  serial get per recursion level is the anti-pattern a plan review rejects.
- Range reads over co-located subspaces: a tuple's relation, satellites and index entries share a
  key prefix, so one range read reconstructs a record in about one round trip.
- In-instance cache of hot immutable data such as schema and reference relations: a memory hit at
  about 100 ns against about 500 microseconds to FoundationDB.
- Prefetch along the plan: a recursive check expands its next level breadth-parallel, so depth
  times round-trip collapses toward depth over parallelism.
- Atomic mutations for hot aggregates: one write and no read round trip.

The store is never on the frame path. A same-datacenter round trip of about 500 microseconds, let
alone a cross-continent one near 150 ms, dwarfs a 6.9 ms frame at 144 Hz, so the headset predicts
locally, the zone ticks in memory, and the store takes the asynchronous latest-wins save. A serial
commit loop reaches only about 1,000 commits per second, so 400K per second comes from pipelined
in-flight commits across many writers, never from batching.

## The Flow engine under the simulator

The engine is a FoundationDB Flow layer in C++ against the fork `V-Sekai-fire/datasource-foundationdb`,
which carries the Windows-support fixes. It runs under FoundationDB's deterministic simulator,
`fdbserver -r simulation` with BUGGIFY, for full-program, seed-reproducible testing of hidama's own
concurrency: many stateless writers, retry, failover and interleavings. A Flow layer uses the
in-process `fdbclient` NativeAPI, which the simulator can determinize, where `libfdb_c` over a
socket cannot. In production the same layer deploys on its own as a stateless client against a real
cluster.

The hexagonal spec is retained as a formal model. FoundationDB is presumed correct for its own
consensus, so the port-level SimStorage idea is dropped in favor of the real simulator. A hosted
deploy exercises hidama's crash-fault behavior across stateless instances. The Elixir Ecto adapter
is retained as the integration surface.

Feasibility holds on the development desk: `libflow` builds with boost from source and jemalloc off; a
hand-written Flow coroutine compiles, links and runs; and a
simulation run is bit-deterministic per seed, where the same seed gives the same Unseed and a
different seed gives a different interleaving. A full custom-workload run under the simulator closes
the remaining verification.

## Emitter-first authoring

Lean stays the authoring and verification layer; a C++20 compiler finishes the build. (8.0 removes the
actor compiler — Flow actors are C++20 coroutines — so there is no separate actor-compiler step and no
mono or C# toolchain.) A Lean handle-based AST emits Flow coroutine C++. No new AST node kinds are needed,
because Flow-awareness is emitter sugar plus a hand-written host-call shim in C++ over `fdbclient`:

- Pointers, FFI, structs and strings are handles, which are unsigned ids with buffer indexing and
  host-calls.
- `await` is an async host-call recognized by name, emitted as `co_await`, so any function that
  transitively contains one is a coroutine returning a `Future`.
- `retry` is an ordinary loop, because the host-call returns a status code (ok, conflict or
  commit-unknown) that the shim converts from a Flow `Error`, so there are no exceptions in the AST.
- `choose` and `when` are a `select` over a future array that returns an index and a value, built
  by the shim from a promise, a per-future tagging actor and loser cancellation, and dispatched by
  an ordinary branch.

A build-time compile-check, emit then a C++20 compiler, validates the emitter's output.

## Stored procedures and the game-sim under Flow

The Flow pivot resolves the open stored-procedure question and reverses an earlier decision.
Because there is no Lean in the runtime call path, the language-crossing risk that motivated
porting libriscv into Lean is gone. hidama vendors libriscv's C++ engine directly, the interpreter
and the emit-C binary translator, behind the host-call shim. The old plan to reimplement RISC-V in
Lean is demoted to a spec-only item: Lean is kept for the emitter and for a RISC-V
decode-and-semantics spec used as a differential oracle.

### Execution model

A step-metered, re-entrant VM is driven by an outer Flow `ACTOR`. Native fibers and ucontext are
rejected. libriscv holds all guest state in a heap `Machine` object and never on the native stack,
so a run returns at any ECALL boundary and re-enters at the saved program counter, for both the
interpreter and the translator. The guest's own host-call shim has two classes. A sync host-call
(fixed-point helpers, staged-buffer reads, the metering log) is serviced inline with no wait. An
async host-call over the `Storage` contract (get, a getRange slice, commit, get-read-version,
watch) stops the guest, the outer actor performs exactly one Flow `wait`, writes the result back
into guest memory, and re-enters. Fairness lives between host-calls: a pure-compute tick is bounded
by a deterministic instruction slice that yields and re-enters, so slicing costs no determinism and
gives BUGGIFY more interleavings.

Two binding modes share the model. A transaction-scoped proc lives inside one FoundationDB
transaction, its host-calls hit that transaction, and the whole run is OCC-retryable by VM
reset-and-replay from a pristine copy-on-write initial memory image. A long-lived zone-sim proc
lives far longer than any transaction: the outer actor is a perpetual tick-and-persist loop, ticks
are transaction-free compute bursts in guest memory, and persistence and durable events each open
their own short transaction, so the 5 s and 10 MB envelope and OCC retry apply per short
transaction and never to a tick or to the guest lifetime. The only AST addition is a VM-handle
host-call family.

### Determinism

The JIT runs everywhere, the same translated path in the simulator and in production, so the
simulator is not blind to the codegen and metering bugs it exists to catch. The JIT is host code
called synchronously on the simulation thread between wait points, invisible to the simulator; the
simulator needs only the host-call stream, its sequence and arguments, to be byte-identical across
replays.

Two senses of determinism stay separate. Simulator determinism is a testing power: because the
guest is fixed-point and all its inputs enter through host-calls the simulator orders, the whole
zone sim runs seed-reproducibly, and reordered commits, dropped saves, reboot, OCC retry and cold
failover all reproduce. Fixed-point guest determinism is the production requirement, needed only
for the bounded replay paths, OCC-retry replay of a short transaction and failover replay of
durable events.

Determinism controls, none introduced by the simulator: ban floats in guest logic and reject a
guest ELF importing float or libm symbols; inject the tick number and seed as host-call inputs and
run a pure-integer PRNG; return host-call collection results key-ordered; allocate dense monotonic
handle ids from a deterministic counter and never cast a host pointer to an int; meter by
retired-instruction and page count at translation-block boundaries and never by wall-clock; and
compile ahead of time at registration rather than inline, content-addressing the shared object by
the guest-ELF hash, the pinned clang version and the codegen flags. The emit-C and clang backend is
preferred over libriscv's native translator for an auditable and reproducible build. A within-sim
differential oracle runs the Lean interpreter and the JIT over a guest-by-seed corpus and asserts
identical host-call traces and final state at every boundary.

### Zone topology and failover in the simulator

Each zone is one long-lived Flow `ACTOR` that owns the libriscv VM as actor state, the shape
FoundationDB's own `storageServer` role uses. The actor acquires a lease, loads the guest and the
save-age snapshot, re-derives the durable view, then loops over a tick timer, a request stream and
a lease renewal. A tick is synchronous native JIT, a black box to Flow that consumes zero simulated
time, so the simulator injects faults only at the surrounding wait boundaries, which is the correct
recovery-point boundary because nothing is durable until a host-call commits.

The no-primary model is preserved by splitting liveness from durability with no new consensus
subsystem. Durability stays stateless and many-writer, with all durable state in FoundationDB and
any instance able to serve. Liveness is zone-affine and single-writer only for liveness, carried by
an ordinary ETNF lease row (zone_id) to (instance_id, lease_version, expiry). Acquire and renew is
a strict-serializable transaction, so mutual exclusion is FoundationDB's concurrency control. Every
save or durable-event commit puts the lease key in its read-conflict set and compare-and-swaps
lease_version, so a paused old owner that resumes finds the lease changed and its stale write
aborts.

Three state classes remove the replay double-apply hazard. Durable authoritative state such as
currency and inventory commits to its own ETNF relations per durable event at RPO 0, and recovery
reloads it to cache rather than replaying to apply. Transient sim state such as positions and AI is
a latest-wins snapshot at the save cadence, rebuildable by client prediction. A versionstamped
durable event log at RPO 0 carries ordering, audit and idempotency, and re-derives the transient
consequences of events past the snapshot watermark. Each hidama zone-host registers as a true
simulated process, so BUGGIFY machine-kills, reboots and partitions hit it against the same
simulated FoundationDB the events commit to. The simulator's commit_unknown_result and
recovery-rollback injection is the adversary for durable-event idempotency, which makes the hardest
case machine-checked and seed-reproducible. A ZoneFailoverWorkload asserts durable events exactly
once by idempotency key, transient loss bounded by the save cadence, and an invariant actor that
fails with the seed if two instances ever hold overlapping valid leases.

### Host-call ABI and metering

There is one host-call catalog and two lowerings. The **relational-logic engine** surface is defined
once in the Lean AST — the guest sees relational ops and the guarded commit, never raw keys; the raw
`Storage`/KV contract is the engine's own lower shim, beneath the guest. The emitter lowers each operation to a direct `fdbclient` C++ call, with an async
operation as a `wait`. The libriscv shim lowers the same operation to a RISC-V ECALL, with an async
operation as stop-guest, actor-wait and resume-guest. Both share the handle model, where every
non-scalar is an unsigned id into per-transaction host tables and a buffer passes as a checked
pointer and length, and both share the status enum (ok, conflict 1020, commit-unknown 1021,
too-old 1007, too-large 2101, meter-exceeded) and the per-operation sync-or-async and byte-cost
tags. The guest ECALL table carries the operation number in a7 and scalars in a0 to a6, and returns
a status in a0 and an out-handle in a1: the relational reads query, getByIndex and aoiRange are async;
writes go through one path, the referee-gated guarded commit (async) — the host reads the REBAC
authority relation and applies the write only if the writer holds it, serializably (grabTxn /
commitTickTxn), so the store is the referee at the ECALL boundary, not the guest; the conflict-free
atomic mutations (sync) and commitDurableEvent (async versionstamped append) are channels of that same
authority-gated commit; raw put, clear and clearRange are not guest ECALLs but the engine's `Storage`
substrate beneath the guarded commit; and handle and buffer alloc, read, write and free are sync.

Metering has two regimes, keyed on whether the guest holds a transaction. For an in-transaction
proc, and for the sim's own short save and event transactions, an instruction budget is the
deterministic proxy for the 5 s wall-clock limit, calibrated well below 5 s on the slowest target,
and a 10 MB byte budget is metered at the host-call boundary and returns too-large as an ordinary
status. An overrun aborts: the actor rolls back the transaction and the OCC retry loop re-runs the
proc, which is sound because a fixed-point guest replays deterministically, and a persistent
overrun raises a hard meter-exceeded. Only a read-only idempotent scan may return a continuation
token and resume at a fresh read version. For the long-lived game-sim guest the tick is not inside
a transaction, so the per-tick instruction budget is a cooperative yield quantum rather than an
abort trigger, and an overrun is a slowed or dropped tick that is logged.

Two commit channels leave the sim with the same ABI. A durable event such as a trade is
guest-initiated: commitDurableEvent appends a versionstamped record in its own short transaction,
and the versionstamp is the idempotency key for 1021 dedupe. The latest-wins save is host-initiated,
by a separate per-zone save actor that snapshots guest memory at a tick-boundary yield, with no torn
read because the guest is suspended, and writes it latest-wins in its own transaction. A sim or
durable guest keeps one outstanding async host-call at a time, reserves `select` for
nondeterminism-tolerant procs, and forbids an async host-call from inside a host-to-guest callback
in the first version, because under BUGGIFY the simulator chooses the arrival order of several
outstanding futures.

## Strong consistency

Every read and write is a FoundationDB transaction, which gives strict serializability. A write
conflict aborts and the stateless caller retries, and nothing is ever resolved by discarding a
write. There is no eventually-consistent replica and no multi-master conflict layer. Secondary
indexes commit in the same transaction as their tuple, so keys, index agreement and
satellite-relation consistency hold at every commit. Eventual consistency and conflict resolution
are forbidden.

## Deployment and deep history

The deployment contract is the Kubernetes API. The store is a set of stateless instances with the
FoundationDB cluster file supplied through a ConfigMap or Secret, run as a Deployment, and
FoundationDB as a StatefulSet or external. No operator or custom resources are needed, because
there is no Postgres component. The specific distribution, managed or self-hosted, is chosen
elsewhere.

The live store is FoundationDB only, on one shared cluster. Per-tenant clusters are a non-goal,
because a well-supported shared cluster subsumes them. Deep history and disaster recovery are an
S3-API object store as a contract, with SeaweedFS expected and FoundationDB's continuous backup
underneath, so the specific product is a separate choice. ZFS encryption protects the data at rest.

## Benchmarks

Benchmarks are first-class and run as a benchmarks game: competitive, reproducible and published.
Each workload ships naive and optimized variants head-to-head against reference implementations: raw
FoundationDB, SQLite-on-FoundationDB, PostgreSQL, CockroachDB (Oxide's FOSS fork
`oxidecomputer/cockroach`), and SpiceDB. Runs are on plain Linux, interleaved A and B over at least
three rounds, with the full guarantees preserved, and a CI workflow carries them. The headline bar
is 400K single-row commits per second on one logical database, strongly consistent and without
batching. The headline capacity bar is to absorb one flagship live event loaded in full: the join
burst, sustained persistence and the reaction spike.

## Non-goals

- PostgreSQL and the peat or Neon components: no PG compute, pageserver, safekeeper, smgr, wal-redo
  or PG extensions. The original need for Postgres dissolved into the need for the relational model,
  which the store satisfies directly.
- Eventual consistency and conflict resolution: forbidden, because every path is a FoundationDB
  transaction.
- Write batching: each write is its own strongly-consistent commit, and throughput comes from
  many-writer scale.
- A primary or a single writer: many identical stateless instances write to one logical store and
  FoundationDB supplies concurrency control.
- Per-tenant clusters: one shared cluster subsumes them.
- Forking fdbserver to embed the engine: FoundationDB has no server-side compute by design, and a
  fork forfeits its upgrades and reliability. The sanctioned server-side compute is the atomic
  mutation.
- OLAP and scan-heavy workloads: the storage is specialized for the small hot working set of OLTP.
- libclang: not used, for code generation or for binding extraction. The emitter emits text from the
  typed Lean AST, and the host-call catalog is hand-written; libclang cannot
  parse the coroutine/`co_await`/`choose` syntax anyway.

## Open questions and residual risks

Open design questions:

- Transport: either add QUIC and HTTP/3 to Flow's transport in the fork, so the RPC is inside the
  simulation, or keep an external transport outside it. The failover workload is driven through
  in-sim Flow request streams, and the external QUIC path is tested separately through the hosted
  crash-fault deploy.
- Windows cross-build: a Flow layer cross-built through llvm-mingw is not yet proven.
- The Nix flake builds FoundationDB and Flow from the fork and produces `.#libfdb_c`. 8.0 removes the
  actor compiler — Flow actors are C++20 coroutines — so the build needs no mono or C# toolchain. Build
  and run steps are in [`building.md`](building.md).
- The storage schema is data, not code: a typed, declarative `schema` relation derives the physical
  key and index layout (spike RFD66606-5019 proves the derived-not-hand-written core). Growing it to the
  typed-attribute, composable-key-expression, Lean-typed surface and folding it into the relational
  engine is open.

Residual risks on the stored-procedure VM, to verify before the flagship milestone:

- R1: the stop-and-resume-at-ECALL semantics of the vendored emit-C translator, with registers,
  program counter and the instruction counter preserved across the native-stack unwind. It is
  proven for the interpreter and for godot-sandbox vmcall, and must be confirmed against the pinned
  libriscv build as a basic-block-boundary suspend contract with a test. This is the load-bearing
  assumption.
- R2: wiring a zone-host into the simulation's process-spawn path so it registers as a true
  simulated process. The lighter fallback, cancel the owning actor and drop guest memory, misses
  partition and packet-reorder faults, so it is for fast unit checks only.
- R3: transport-in-sim. Input over an external transport leaves routing and failover outside the
  simulation.

## The design, split across docs/design/

1. [**The design**](design/the-design.md) — the Record Layer pattern, hexagonal ports and adapters, the
   ETNF relational contract, and the information-theoretic encoding.
2. [**Scaling, consistency and access**](design/scaling-consistency.md) — 400K commits/s on one logical
   database, round-trip efficiency, strong consistency, the REBAC contract, and the RISC-V
   stored-procedure sandbox.
3. [**Capacity and delivery**](design/capacity-delivery.md) — save-age latency, the flagship-event
   capacity target, milestones, verification, benchmarks, delivery, non-goals, and the API combinators.
4. [**Edge and transport**](design/edge-transport.md) — how a client reaches the store: HTTP/3 in
   `fdbserver`, the three-terminator model, owner-redirect routing (Mode A/B), designated-gateway CID
   bootstrap, and the routable Connection-ID as a capability.

Empirical scaling rationale: [`commit-scaling`](design/commit-scaling.md) (spike 5012). Guest
capabilities are macaroons minted from REBAC (RFD66606-2288); networked-physics authority, zone
hand-over, the cross-cluster transfer, and a content-addressed asset store on ETNF are built in
[spike 5014](../spike/5014-netphys-rebac/README.md) (`domain/spec/Hidama/{Authority,Zone,Transfer,Macaroon,Asset}.lean`).

## Next steps

1. Grow the relational-logic engine: `web_serve` (the ordered chunk fold plus 200/404) and `rebac_apply`
   through the guarded commit, then the typed, indexed schema surface (spike 5019), the Ecto adapter, and
   ETNF conformance.
2. The fdbserver HTTP/3 data plane ([spike 5018](../spike/5018-fdbserver-quic-dataplane/README.md)): the
   authority request path and static-asset GET serving behind the sans-io fz_quic core, BUGGIFY-gated.
   The real-socket transport is in place (`FlowQuicUdp`: fz_quic over Net2/Sim2 `IUDPSocket`).
3. The hosted crash-fault deploy, and the 400K-commits/s measurement on a tuned multi-proxy cluster.

Build and run steps: [`building.md`](building.md).
