# RFD66606-5001: the FdbStorage FFI shim

Status: draft · Site 5 (`hidama-fdb`, arc `urn:oid:1.3.6.1.4.1.66606.1.5`) · Date: 2026-11-29

Full identifier: `urn:oid:1.3.6.1.4.1.66606.1.5.5001`. Numbering follows RFD66606-1000 in
`V-Sekai-fire/rfds`; this repository holds site 5's register in [`SERIALS.md`](SERIALS.md).

## Hook

Every byte hidama stores crosses one seam: the FFI shim between the engine and FoundationDB. Today
that seam is `adapters/c/fdb_shim.{h,c}` plus `adapters/lean/Adapter/Fdb/ffi/glue.c`, a blocking C wrapper
over `libfdb_c` that the Lean `FdbStorage` adapter calls through `@[extern]`.

## Intrigue

ADR 0001 (closed PR #1, superseded by this RFD) moved the engine to an FDB Flow (C++) layer so it
can run under FDB's deterministic simulator. A Flow engine cannot keep calling `libfdb_c` over a
socket, because the simulator can only determinize the in-process `fdbclient` NativeAPI. So the shim
has to change shape without changing the `Storage` contract that every gate and `MemStorage` is
written against. If the contract moves, every test written so far is testing the wrong thing.

## Decision

The shim is the one place FDB types exist. Everything above it sees the `Storage` contract only.

1. **The contract is fixed.** `open`, `begin`, `get`, `set`, `clear`, `getRange(lo, hi)`,
   `atomicAdd`, `commit -> CommitResult {ok, conflict, commitUnknown}`, with FDB 1020 mapped to
   `conflict` and 1021 to `commitUnknown`. 1021 is never silently retried, because its outcome is
   genuinely unknown; idempotency comes from versionstamp dedupe above the shim.
2. **Handles, not pointers.** Databases, transactions and buffers cross the seam as unsigned ids.
   Key and value arguments are borrowed (`@&` on the Lean side, `b_lean_obj_arg` in C); results are
   copied into owned buffers before the next op on that transaction.
3. **Errors are status codes, never exceptions.** The shim turns a Flow `Error` (or an `fdb_error_t`)
   into a code, so optimistic-concurrency retry is an ordinary loop in the emitted code.
4. **Two implementations, one header.** `libfdb_c` shim (as built, API 730, blocking, one network
   thread) stays as the M1 production path and integration gate. The Flow host-call shim
   (`fdbclient`, against `V-Sekai-fire/datasource-foundationdb`) implements the same calls as
   `ACTOR Future<T>`: an async host-call recognised by name is emitted as `wait(...)`, and a
   `select(futures[]) -> (index, value)` call (Promise plus per-future tagging actor plus loser
   cancellation) covers `choose/when`, timeouts and loop-choose.
5. **The 5 s / 10 MB envelope is visible.** `getRange` reports `more` when FDB truncates; the caller
   resumes from the last key. No snapshot reads and no GRV cache, so reads stay strictly
   serializable.

## Exit

The milestone is done when all of these hold:

- the same gate suite (smoke and statelessness, many-writer, large-record split) passes against
  `MemStorage`, the `libfdb_c` shim, and the Flow shim, with no change to the gates;
- a Flow-shim workload runs under `fdbserver -r simulation` with BUGGIFY and is bit-deterministic
  per seed (same seed gives the same `Unseed`);
- the existential unknowns below each have a go or no-go verdict with evidence.

## Open: existential unknowns

Six feasibility unknowns gate the Flow shim; their spikes and the verdict table are tracked
separately and will be recorded in this RFD as each closes. The first is the one that can kill the
design:

- **U1. JIT suspend and resume.** A stored procedure runs in the RISC-V sandbox under JIT. When a
  guest makes an async host-call (`get`, `commit`), the Flow actor must `wait`, so the JIT'd guest
  has to suspend at that call and resume later on the same deterministic state. If it cannot, stored
  procedures are limited to synchronous host-calls or must be interpreted.
- **U2 to U6.** To be filled in from the spike thread's verdict table.

## Not decided here

- Transport (QUIC/HTTP-3 inside Flow's transport, or outside the simulation): ADR 0001 item 5.
- The rename of code identifiers from `hidama` / `Hidama` to `hidama`: separate code PR.
