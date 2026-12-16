# Stored procedures and the game-sim-as-stored-proc under the Flow engine

Closes the open item left when the engine moved from a Lean client to a Flow (C++) layer run under FDB's deterministic simulator. Replaces the stored-proc treatment at RFD lines 305–350 and the "port libriscv to Lean" decision at line 66/318–323.

**Headline:** the Flow pivot is a net simplification, not a complication. The stored-proc VM is now a plain C++ component living inside the Flow layer, so the RFD's highest-risk item — "reimplement RISC-V in Lean to avoid a fragile Lean↔C++ FFI" — dissolves: there is no Lean in the runtime call path. **Vendor libriscv's C++ engine directly** (interpreter + emit-C binary translator) behind the host-call shim. Lean is retained only for (i) the emitter that generates the Flow executor actor and the host-call shim, and (ii) the RISC-V decode/semantics spec used as a differential oracle. "Reimplement RISC-V in Lean" is demoted to a spec-only item.

## Execution model

**Decision: a step-metered, re-entrant VM driven by an outer Flow `ACTOR`. Reject native fibers/ucontext.**

libriscv holds *all* guest state (registers, PC, memory) in a heap `Machine` object, never on the native C++ stack. So `vm->run()` returns to its caller at any ECALL boundary and is re-entered to resume from the saved PC — true for both the interpreter and the emit-C→clang→`dlopen` translator, because an ECALL is already a translation-block boundary and the syscall handler calls `machine.stop()`. There is no native call chain to preserve across suspension, which removes the only reason to consider fibers. Fibers would add a second, Sim2-opaque scheduler, per-VM native stacks, and harder OCC reset — all fighting Flow's deliberately stackless design. One scheduling authority (Flow/Sim2) only.

The guest's host-call shim is the inner analog of the engine's own host-call shim, one level down. Two host-call classes:

- **Sync** (fixed-point helpers, reads from an engine-staged buffer, metering log): serviced inline, write `a0`, return. No stop, no `wait()`. Engine equivalent = a plain C++ call.
- **Async** (any relational-engine op that yields an FDB future — a relational query / AOI range-slice / the referee-gated guarded commit / getReadVersion / watch): the handler copies `{selector,args}` out of guest memory, calls `machine.stop()`, returns. The outer actor then performs **exactly one** Flow `wait()` on the future, writes the result back into `a0`/guest memory, and re-enters. Engine equivalent = `wait(...)` with the function promoted to `ACTOR`.

Outer executor loop (one actor per running proc):

```
loop {
  VMStatus st = vm->run(sliceBudget);   // plain C++ call, no wait; sync host-calls serviced inside
  if (st == Halt)         return vm->result();
  if (st == HardMeterOut) throw proc_metered_out();        // 5s/10MB envelope
  if (st == SliceYield)   { wait(yield()); continue; }      // fairness
  PendingHostCall req = vm->takePending();
  HostCallResult res  = wait(serviceStorageCall(tr, req));  // the single Flow wait; Sim2 orders it
  vm->writeResult(req, res);
}                                         // re-enter: guest resumes right after the ECALL
```

`serviceStorageCall` re-enters the engine's own emitter-generated `Storage` actors — the proc gets no parallel I/O path of its own.

**Cooperativeness lives between host-calls, not in the suspension.** A pure-compute tick over guest memory is one long native burst with no `wait()`; left unbounded it hogs the single reactor thread (and in sim starves every simulated process). So bound every `vm->run()` by an instruction slice, return `SliceYield` at the limit, `wait(yield())`, re-enter. Slice boundaries are deterministic (instruction count); `yield()` is Sim2-scheduled — so slicing costs no determinism, keeps the reactor cooperative, gives BUGGIFY more interleavings, and avoids Flow slow-task trips.

**Two binding modes, same exec model**, differing only in the outer actor's control structure and which transaction a host-call targets:

1. **Transaction-scoped proc** (the multi-statement body pushed into a proc, per RFD line 386): guest lifetime ⊆ one FDB transaction; host-calls hit that ambient `tr`; the whole run is OCC-retryable by **VM reset-and-replay** on `1020 not_committed` (model composes with FDB's retry loop precisely because `Machine` state is reified and resettable — keep a pristine initial memory image, CoW). Metered 5 s / 10 MB.
2. **Long-lived zone-sim proc** (the flagship "cut a layer"): guest lifetime ≫ any transaction. The outer actor is a perpetual tick+persist loop; ticks are **transaction-free** compute bursts in guest memory (sliced as above, never a commit per tick); persistence and durable events each open their own short transaction. The 5 s / 10 MB envelope and OCC retry apply **per short transaction**, never to the tick or the guest lifetime.

**No new AST node kinds** (consistent with the engine's handle discipline). The VM, lease, and snapshot are handles (uint id + host-calls); async host-calls are name-recognized and emitted as `wait()`, so the zone-host function auto-promotes to `ACTOR`. The only addition is a VM-handle host-call family.

## JIT & determinism

**Decision: run the JIT everywhere — the same translated path in the simulator and in prod. Do *not* run interpreter-in-sim / JIT-in-prod.** Interpreter-in-sim would make the simulator — the entire correctness oracle — blind to exactly the JIT, codegen, and metering bugs it exists to catch. The JIT is just host code called synchronously on the sim thread between `wait()` points; the simulator never needs to understand it. It only needs the **host-call stream (sequence + args) to be byte-identical across replays**. Everything internal to the guest (registers, JIT'd code addresses) is invisible to Sim2.

Keep **two senses of determinism separate**:

- **Sim2 determinism = a testing superpower.** Because the guest is fixed-point and all its inputs enter via host-calls that Sim2 orders, the entire zone sim runs seed-reproducibly under the simulator. You can BUGGIFY-inject reordered commits, dropped saves, instance reboot, OCC retry on a persistence txn, and cold failover, and get a reproducible trace. You test "cut a layer" failover/save-age *in* the simulator, not only in prod.
- **Fixed-point guest determinism = the prod requirement**, needed only for the bounded replay paths: OCC-retry replay of a short txn, and failover replay of durable events. In prod the sim is a stateless client with no Sim2; wall-clock cadence and real net are nondeterministic and that is fine.

**Determinism controls, by source** (the same set that threatens lockstep determinism in prod — none is introduced by the simulator):

- **Float:** ban floats in guest logic — fixed-point only. Hard lint: reject guest ELFs importing float/libm symbols. Where genuinely unavoidable: strict IEEE, `-ffp-contract=off`, no fast-math, SSE2 only, no x87, no host `libm`/transcendentals.
- **Wall-clock / RNG:** none ambient. Tick number and seed are injected as host-call inputs; the guest runs its own pure-integer PRNG. Under sim the seed comes from `deterministicRandom()`.
- **Iteration order:** host-call collection results are always key-ordered (the `Storage`/FDB range contract already is); never expose an unordered host container to the guest.
- **Handles:** dense, monotonic ids from a deterministic host counter — **never a host pointer cast to int.** This also closes the JIT-address-layout channel and dovetails with the engine's handle model.
- **Metering:** by retired-instruction count + page count, checked at translation-block boundaries, never wall-clock (see next section).
- **Compilation:** **AOT, not inline JIT.** emit-C→clang→`dlopen` is a blocking, real-latency, nondeterministic op — never on the reactor. Compile guests ahead of time at registration; content-address the `.so` by `(guest-ELF hash, pinned clang version, codegen flags)`. Under the simulator, load the pre-built `.so` (or fall back to the interpreter for the differential corpus only).

**Prefer the emit-C/clang backend over libriscv's native binary translator** for the determinism guarantee: emitted C + pinned clang flags are auditable and reproducible; the native translator targets speed, not lockstep, and would need a determinism audit/patch (route any `rand`/`clock_gettime`/`mmap`/thread through deterministic shims). Build libriscv + guest driver with identical flags in sim-CI and prod.

**Close the model-is-not-system gap with a 3-way differential.** The Lean reference interpreter is demoted from "the sim's executor" to a **within-sim differential oracle**: a sim gate that, per seed over a guest×seed corpus, runs interpreter and JIT and asserts identical host-call traces and final state at every host-call boundary. This catches JIT determinism and miscompile bugs inside the simulator framework. The interpreter is 10–30× slow but runs only on the corpus, never on the 100K-player event.

## Topology & failover-in-sim

**Decision: each zone is one long-lived Flow `ACTOR` owning the libriscv VM as actor state.** This is idiomatic — FDB's own roles (`storageServer`) are written exactly this way, looping forever owning in-memory state. Emitted shape: acquire lease (txn) → load guest → load save-age snapshot → restore guest memory → re-derive durable view → `loop { choose { when(delay TICK) { tick; if saveDue persist } when(req = waitNext reqStream) {…} when(wait leaseRenew) { throw lease_lost } } }`. The tick is synchronous native JIT — a black box to Flow, consuming zero simulated time but real CPU — so the simulator can inject faults only at the surrounding `wait()`/host-call boundaries. **That "between-host-call" kill granularity is the correct RPO boundary** (nothing is durable until a host-call commits): the limitation is a feature.

**Preserve the no-primary model by splitting liveness from durability** — no new consensus subsystem:

- **Durability stays stateless/many-writer:** all durable state in FDB; any instance can serve.
- **Liveness is zone-affine = single-writer-for-liveness** (the RFD's per-zone save thread), *not* single-writer-for-durability. Zone-affinity is a **lease that is an ordinary ETNF row** `(zone_id) → (instance_id, lease_version, expiry)`. Acquire/renew is a strict-serializable FDB transaction, so mutual exclusion *is* FDB's concurrency control. No coordinator.
- **Fencing (zombie-owner):** every save/durable-event commit includes the lease key in its read-conflict set and CASes `lease_version`. A paused old owner that resumes finds the lease changed and its stale write aborts. FDB gives fencing tokens for free.

**Refine the RFD's state classes into three, which removes the replay double-apply hazard** at RFD line 348 ("reload checkpoint + replay durable events"):

1. **Durable authoritative state** (currency, inventory): committed to its own ETNF relations per durable event, RPO 0. Recovery = **reload-to-cache, never replay-to-apply.**
2. **Transient sim state** (positions, AI, animation): latest-wins snapshot, RPO = save cadence, rebuildable by client prediction.
3. **Durable event log:** versionstamped append, RPO 0, for ordering/audit/idempotency and to **re-derive** transient consequences of events since the snapshot watermark.

So "replay durable events" means: read events with versionstamp > snapshot watermark and re-derive the *transient* view. Authoritative state never double-applies because it lives in relations, not in a replayed log. Fixed-point guest = replayability.

**Failover is fully exercisable in the simulator, which is the exact right oracle.** Register each hidama zone-host as a **true simulated process** (not a tester-local actor) so BUGGIFY machine-kills/reboots/partitions hit it against the same simulated FDB the durable events commit to. Killing the lease-holder is the real failover trigger; a survivor acquires the orphaned lease, reloads the snapshot, re-derives, resumes. Kill-mid-tick lands at the next `wait()` boundary: guest memory (actor state) is destroyed = transient loss modeled precisely; FDB-committed state survives = RPO 0. **Key leverage: the simulator's `commit_unknown_result` (1021) and recovery-rollback injection is the exact adversary for durable-event idempotency** ("did my trade commit?") — the hardest correctness case becomes machine-checked and seed-reproducible. This is the single strongest argument for the pivot.

Write a `ZoneFailoverWorkload : TestWorkload`: load-gen streams idempotency-keyed durable events + transient updates against an in-workload oracle; a fault injector kills the lease-holder at random simulated instants (compose with `MachineAttrition`); survivors grab orphaned leases and resume. Assertions: durable events present exactly-once (dedupe by idempotency key; for `commit_unknown` a retried key must be present exactly once — validates versionstamp idempotency); transient loss bounded by save cadence; and an in-sim **invariant actor** fails immediately (with the seed) if two instances ever hold overlapping valid leases. Use a tiny deterministic stub guest for cheap seed sweeps; the real guest gets separate perf/determinism tests.

## Host-call ABI & metering

**Decision: one host-call catalog, two lowerings.** Define the **relational-logic engine** host-call surface once in the Lean AST — the guest sees the engine's relational ops (queries + the referee-gated guarded commit), never raw keys; the `Storage` contract (raw KV get/set/clear) is the engine's own lower shim, one level down, not a guest surface. (This is the design **target**; the shipped Stage A guest surface is the minimal byte-key op 30/31/32 below — the relational query surface + per-write authority are what it grows into.) The emitter lowers each op to a direct `fdbclient` C++ call (async → `wait()`); the libriscv shim lowers the *same* op to a RISC-V ECALL (async → stop-guest / actor-wait / resume-guest). This is the engine's await-as-`wait()` rule applied a second time at the guest boundary. Shared across both: the **handle model** (every non-scalar = a uint id into per-txn host tables — key/value buffers, range cursors, future tokens; buffers passed as checked `(guest_ptr, len)` views), the **status enum** (`OK` / `CONFLICT 1020`→retry / `COMMIT_UNKNOWN 1021`→versionstamp-dedupe / `TOO_OLD 1007` / `TOO_LARGE 2101` / `METER_EXCEEDED`), and the per-op `(sync|async)` + read/write byte-cost tags.

Guest ECALL table (`a7`=op#, scalars in `a0..a6`), all scoped to the current Flow transaction. **Current (Stage A, shipped):** a minimal **byte-key** surface — op 30 `set(keyPtr,keyLen,valPtr,valLen)` stages a non-authority write (`valLen==0` clears), op 31 `get(keyPtr,keyLen,outPtr,outCap)→len/-1` is a raw byte read, and op 32 `commitGuarded(authKeyPtr,authKeyLen,writer,mode)` (`mode`∈claim/keep/release) is the referee-gated authority-write path — the host tracked-reads the pre-existing `authKey`, allows per mode (claim: unowned or ==writer; keep/release: ==writer), and **owns the authority write itself** so the guest can never stage the authority key (closing a read-your-writes steal), returning committed/denied/conflict. **Target (design, ahead of Stage A) — the relational-engine surface, not raw KV:** **reads** become `query` / `getByIndex` / `aoiRange` (async — relational lookups and the AOI range over the positional/Morton keyspace, results key-ordered); **writes** go through one path, the **referee-gated guarded commit** `commit` (async — the shim validates the writer's REBAC *authority* relation inside the strict-serializable commit, à la `commitTickTxn`/`grabTxn`; a write lands iff the authority check passes — the store is the referee); the conflict-free `atomicMutation add|min|max|and|or` (sync — the reaction-spike path) and `commitDurableEvent` (async, versionstamped append+commit, idempotent) are channels of that same commit path, likewise authority-gated; `select(futures[])` (async — discouraged in sim/durable guests, see risks); handle/buffer `alloc`/`read`/`write`/`free` (sync). Raw `put` / `clear` / `clearRange` are **not** guest ECALLs — they are the engine's `Storage` substrate, invoked only beneath the guarded commit, never handed to a guest. The guaranteed invariant — today and target — is that the referee **owns the authority relations** (`holds`/`owner`): a guest can neither forge nor steal authority. Enforcement lives at the **host ECALL boundary**, never in guest code: the host reads the authority relation and applies the write only if the writer holds it, serializably (`grabTxn` / `commitTickTxn`); the guest supplies only behaviour and scenario, never the authority decision — so even a buggy or hostile guest cannot bypass the referee (it cannot self-check its way around it, because the check is the host's). Scope note: today the guarded commit guards the one `authKey` passed, so a guest may stage other non-authority writes (clock/transform) that land iff that guard passes — **per-write authority** (every key checked) is the target above.

**Metering — two regimes, keyed on whether the guest currently holds an FDB transaction:**

- **Regime 1 — in-transaction procs** (transaction-scoped procs, plus the sim's own short save/event child txns): **instruction budget** is the deterministic proxy for the 5 s wall-clock limit (a count is seed-reproducible; wall-clock is not — mandatory under the simulator), calibrated well below 5 s on the slowest target. **Byte budget** is 10 MB, metered at the host-call boundary via cumulative read/write counters; over the cap returns `TOO_LARGE` as an ordinary status (no trap). **Overrun = abort:** the actor rolls back the Flow txn (nothing committed) and the engine's OCC retry loop re-runs the proc — sound because fixed-point guests replay deterministically; persistent overrun → hard `METER_EXCEEDED`. No cross-txn continuation for read-write procs (the read version is dead). Only read-only idempotent scans may return a continuation token and resume at a fresh read version (the RFD's bounded continuation slices).
- **Regime 2 — the long-lived game-sim guest:** it ticks in guest memory and is *not* inside a transaction, so 5 s / 10 MB does **not** apply to the tick. Its per-tick instruction budget is a **cooperative yield quantum** (fairness with the Net2 run loop), not an abort trigger — overrun = a slowed/dropped tick, logged; the sim degrades, never aborts. FDB is touched only via short child transactions, each individually under Regime 1, aborting/retrying independently without killing the sim.

**Two commit channels out of the sim, same ABI, different durability:**

- **Durable events** (trades/purchases): **guest-initiated.** `commitDurableEvent` → the shim appends a versionstamped record in its own short txn and commits through the referee-gated commit path (the write lands only if the guest holds the authority relation); the versionstamp is the idempotency key for 1021 dedupe. Async to the tick: the guest fires it and keeps ticking (player state shows pending until the future resolves). Always its own short txn (batching multiple events per commit is a follow-up).
- **Latest-wins save:** **host-initiated, not a guest host-call.** A separate per-zone save actor snapshots guest memory at a tick-boundary yield (guest suspended → no torn read; cheap precisely because Flow is cooperative, not threaded) and writes it latest-wins in its own transaction, single-writer, newer superseding in-flight older (the RFD's single-writer backpressure).

**One outstanding async host-call at a time** for sim/durable guests (serialize I/O — matches "ticks in memory, rarely does I/O"). Reserve `select` for nondeterminism-tolerant procs, and **forbid async host-calls from inside host→guest callbacks in v1** (callbacks pure/sync) to keep the loop flat. Both rules exist because under BUGGIFY the simulator chooses the arrival order of multiple outstanding futures, which would break seed-reproducibility unless the guest is order-insensitive.

## Residual open risks

**Genuinely unresolved (verify before the flagship milestone):**

- **R1 — Stop/resume-at-ECALL semantics of the vendored emit-C translator.** The entire exec model rests on `vm->run()` returning at an ECALL and re-entering at the saved PC, with registers, PC, and the instruction counter preserved across the native-stack unwind, for the **translator** and not only the interpreter. It holds for the interpreter and godot-sandbox vmcall; **must be confirmed against the pinned libriscv build** as a basic-block-boundary suspend contract with a test. This is the load-bearing assumption.
- **R2 — Registering hidama instances as true simulated processes.** Recommended for real partition/attrition coverage, but wiring `zoneHost` into the simulation's process-spawn path is the main implementation unknown for the failover gate. The lighter fallback (cancel the owning actor + drop guest memory) misses network-partition/packet-reorder faults, so it is for fast unit checks only.
- **R3 — Transport-in-sim.** If zone input arrives over an external (non-Flow) transport, routing/failover is outside the simulation. Drive the failover workload through in-sim Flow request streams so the whole loop is determinized; test the external QUIC path (the hosted crash-fault deploy) separately.
- **Minor-open:** whether persistence/event txns inside the long-lived sim reuse one executor actor or spawn child actors (affects backpressure vs the per-zone single-writer save model).

**Known and mitigated (must be built/enforced, but the approach is settled):**

- **Guest determinism is outside the simulator's guarantee.** Sim2 determinizes Flow/FDB, not the native JIT; guest nondeterminism silently breaks replay-failover and is invisible to the FDB sim. Mitigation = the 3-way differential oracle, CI-gated; fixed-point + deterministic/zeroed alloc is load-bearing, not optional.
- **JIT determinism of the native translator is unproven** → prefer the auditable emit-C/clang backend; content-address and version the `.so`; require interpreter≡translator guest-visible equivalence as a tested invariant.
- **Metering calibration** (instructions ↔ 5 s / 10 MB) is empirical and drifts with JIT perf. Enforce **both** the instruction budget and the real FDB limits (belt-and-suspenders); budget the 10–30× slower interpreter oracle separately/offline.
- **Cold-failover latency = lease TTL** — an availability knob distinct from data RPO. Short TTL = faster failover but more renew traffic and more false failovers under GC/partition. Fencing makes a false failover safe (stale writes abort) but causes a brief dual-tick that the invariant actor must assert resolves to one survivor. Measure the distribution in the workload.
- **Reactor fan-in:** a guest compute burst occupies the single reactor thread → host one (or a few light) zone guests per process and scale by process/pod count, matching the RFD's ~1,200 guests / AOI sharding. A thread-pool escape hatch for heavy ticks breaks Sim2 (off-thread work is unordered, diverging sim from prod) → default no, prod-only flag.
- **Save-snapshot cost** must fit the tick's yield quantum → CoW or serialize-at-yield on the working set, else large zones stall the tick.
- **Guest-memory save/restore is ABI-versioned** and now part of the C++/Flow codebase, inheriting the same crash-safety/determinism bar; changing it still requires a coordinated engine+guest restart.
