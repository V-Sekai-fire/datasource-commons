# RFD66606-5011 — the Flow RISC-V interpreter does real FDB storage

Closes the top open risk of the resolved architecture (**R-INT-STORAGE**): 5010 proved the RV64I
interpreter runs as a Flow actor with a *trivial* ECALL (`delay(0)`); this proves the actual
authoritative-zone mechanism — the guest's ECALLs drive the **Storage contract against the ambient
FoundationDB transaction**, and the async ops are a Flow `wait()` in the interpreter loop, so the
guest suspends on the FDB future and resumes with the result.

## Apparatus

`FlowRVStore.actor.cpp` is a `TestWorkload`: the 5010 RV64I interpreter plus ECALL servicing against
a `Transaction`. The embedded guest (`guest.c`, `flowrvstore_guest.h`) is register-only — the
"storage" is FDB, reached only through host-calls:

- `op 20 set(a0=index, a1=value)` → `tr.set` (sync)
- `op 21 commit` → `wait(tr.commit())` (async — a Flow wait), then a fresh read version
- `op 22 get(a0=index) → a0` → `wait(tr.get(...))` (async), result written back into the guest's `a0`
- `op 1 report` / `op 93 exit`

The guest sets 16 keys (`i → 3i+1`), commits, reads them all back and sums. `check()` re-reads the
16 keys from FDB and confirms each is present with the right value.

```
FDBSERVER=.../build/bin/fdbserver   # fdbserver with FlowRVStore compiled in
$FDBSERVER -r simulation -f FlowRVStore.toml -s <seed> -b on
```

## Result (2026-11-29) — PASS

```
seed 12345  Report="376" Expect="376" Ecalls="35" Present="16"  unseed=41220  (both runs)
seed 99999  Report="376" Expect="376" Ecalls="35" Present="16"  unseed=50950  (both runs)
```

- **Real storage:** 16 keys committed to the simulated FDB and read back (`Present=16`); the guest's
  summed read-backs equal the independent expectation (`376`).
- **ECALL = `wait()` on an FDB future:** `commit` and `get` suspend the interpreter on the real FDB
  future and resume with the result — the authoritative storage host-call path, end to end.
- **Deterministic:** same sim-seed → same Unseed; different seed → different interleaving; 0 asserts.

## Scope

RV64I register-only guest; storage is get/set/commit (no watch, no range, no atomics yet), one
transaction at a time. Together with 5010 this is the authoritative zone guest doing storage under
the deterministic simulator. Follow-on: range/atomic ops, the lease (5008) as the authority relation
guarding the commit, full RV64 + ELF (R-INT-DEPTH).
