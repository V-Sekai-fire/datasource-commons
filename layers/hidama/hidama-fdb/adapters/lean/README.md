# Hidama — the Lean core + adapters

Hexagonal: a pure Lean domain behind an FDB-shaped `Storage` port.

```
Core/        relations, tuples, keys, ETNF/satellites, native value codec,
             the relational-logic engine (algebra + safe recursion / fixpoint). Pure: no I/O.
Adapter/
  Fdb/       FdbStorage — the Storage port over libfdb_c (adapters/c/fdb_shim). Production.
  Mem/       MemStorage — in-memory, honoring the same contract (ordering + strict
             serializability + atomics) for fast unit tests without a cluster.
Abi/         @[export] C ABI (→ include/hidama.h, libhidama).
Rpc/         the native HTTP/3 (QUIC) RPC server over the C ABI.
```

The `Storage` port models FDB faithfully (ordered keys, strict-serializable txns, getRange with
streaming modes, parallel futures, atomic mutations, 5 s/10 MB + continuations). The core never
calls `libfdb_c` directly. Invariants are proved in `domain/spec/`.

Populated starting at M1.
