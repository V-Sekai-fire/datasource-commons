# hidama existential unknowns — verification verdict (2026-11-29)

Checked the load-bearing unknowns of the Flow architecture (investigation + small isolated tests,
run read-only against a busy host). **No architecture-threatening blockers.**

| Unknown | Verdict | Evidence | Next action |
|---|---|---|---|
| **U1** VM suspend/resume at `ECALL` under JIT (the hinge) | **feasible** | Vendored libriscv (godot-sandbox submodule) honours `resume()`/`stop()` under both JIT backends; godot already ships this as coroutine suspend/resume + host write-back | Standalone write-back run when CPU frees (one light build) |
| **U2** emitter → stock FDB actorcompiler | **feasible** | *Ran it*: a representative `.actor.cpp` (await/retry/choose-via-select/handle-FFI) → actorcompiler → 1104-line state machine; gcc 13 `-std=c++20 -fsyntax-only` clean | Encode the emitter invariant (no `return` inside a compound stmt → `FAC1000`); keep the probe as a golden fixture |
| **U3** JIT determinism (+ fixed-point) | **feasible-with-risk** | Integer/fixed-point JIT path is bit-deterministic; FP diverges (observed from a single `-ffp-contract` flip) | Trap guest F/D opcodes; pin the AOT toolchain (`-ffp-contract=off`, no fast-math, in the cache hash); forbid in-sim `cc` (dlopen cached `.so`); prove in-sim BUGGIFY determinism |
| **U4** HTTP/3 (QUIC) in Flow | **keep external** | Flow has simulated UDP but no QUIC lib, and TLS is punted/stubbed in sim → in-sim QUIC determinism isn't worth it | Terminate QUIC/HTTP-3 at a stateless gateway; in-sim RPC on Flow's TCP `IConnection` |
| **U5** Windows Flow cross-build (llvm-mingw) | **feasible-with-risk, non-load-bearing** | llvm-mingw toolchain physically absent; FDB has zero in-tree mingw path (MSVC hardwired). Actorcompiler is NOT a blocker (runs on mono Linux) | Fallback = native-MSVC or ship the Linux binary; or author a `CMAKE_SYSTEM_NAME=Windows` toolchain file + gate MSVC flags behind `MSVC` not `WIN32` |
| **U6** Nix flake build | **feasible-with-risk** | nixpkgs ships a maintained FDB 7.3.68 derivation that already solves boost/mono/rocksdb-off | Adapt it to the fork rev, build only `flow`+`actorcompiler`; `nix build` still unrun; version-drift patches unverified |

**400K commits/s:** NOT checkable on this host — needs a tuned multi-commit-proxy FDB cluster on real
Linux (not WSL, not a single-process sim). A measure-later throughput item, not a design blocker.

**Bottom line.** The scariest pair (U1 + U3 — "can a JIT'd guest suspend/resume at host-calls *and*
stay deterministic under BUGGIFY?") resolves favourably on the fixed-point integer path, and libriscv
already does the suspend/resume in godot production. U2 (the emitter approach) is in fact exercised
and works. U4 is an architectural decision (QUIC external). U5 is a deployment convenience with
fallbacks. Nothing forces a rethink. Disciplines to encode: U2 emitter lint, U3 trap-floats + pinned
AOT + no-in-sim-compiler.
