# Changelog

The frontier-learning record of iterative work on this fork: what was tried, whether the pre-registered
gate held, what was kept, and what was not measured.

## 2026-12-18 — IslandAuthority as a recruited role (Level 1), and the Seam-A error-type fix it forced

### What was tried

Make `ISLAND_AUTHORITY` a real recruited FoundationDB role (the nine V-Sekai commons roles were registered
as name-only stubs). Level 1 is guest-free: the ClusterController recruits one IslandAuthority singleton
(knob-gated, default off), it broadcasts its interface in `ServerDBInfo`, claims zone 0's island lease, and
commits heartbeat ticks under its epoch. The role runs on Flow's event loop (Net2 in production, Sim2 under
simulation) over the netphys Seam-A transaction adapter — no separate process, no raw POSIX.

### Pre-registered success (defined before the run)

`IslandAuthorityGate` (new workload) is BUGGIFY-green: fork-free, two same-seed runs print a bit-identical
`Unseed`, and the gate asserts the interface is present in `ServerDBInfo`, the recruited role holds zone 0's
lease (owner == the interface's `leaseOwnerId()`), and the durable tick advanced. Planted control: knob off
=> no role recruited => the gate's `ASSERT(verified)` fails the run.

### What the gate caught

The first run failed, and correctly: the role died with `unknown_error(4000)` on the churn seeds. Root cause
was pre-existing and not in the role. The netphys lease/rebac templates caught a plain `netphys::TxnError`
(a non-`Error` struct) by concrete type. Over the Flow adapter that can never work — Flow's coroutine promise
maps any non-`Error` exception to `unknown_error(4000)` at the Future boundary — so the templates' catch could
never fire on the Flow seam. The prod (`CTask`) and in-memory (`MemTxn`) task promises rethrow the stored
exception unchanged, so the path had simply never been exercised over Flow with an error before.

Fix: an associated error type on the `NetphysTxn` concept. Each adapter declares `using Error` and
`static int code(Error const&)`; the Flow adapter surfaces Flow's own `Error`, prod and in-memory keep
`TxnError`; the core catches `typename Txn::Error` and switches on `Txn::code(e)`. This keeps `libnetphys`
Flow-free: only `NetphysFlowTxn.h`, already on the Flow side, names `::Error`, and `netphysd` (a plain
`add_executable` with no Flow) still links. The owner rescinded the carve's "libnetphys stays Flow-free" rule
on 2026-12-18 in favour of correctness; this fix did not need to cross that line. One NetphysCore terminal
catch that lacked a cancellation branch now rethrows `actor_cancelled` explicitly (over Flow that code now
reaches the catch).

### Result (kept)

With the fix, `IslandAuthorityGate` is green on seeds 101, 202, 303: each same-seed pair has a bit-identical
`Unseed`, `IslandAuthority_Error == 0`, every restart is a clean fence or halt (`Start == 1 + Fenced +
Halted`), and the gate verified lease-held + tick-advanced. The planted control fails by the hard assertion on
all three seeds with no lease ever claimed. All 19 netphys tool targets still compile; the `lease_`, `route_`
and `ghost_differential` tools pass with their planted controls firing. Library derivations (`libfdb_c`,
`fdb-runtime`, `fdbserver-lib`) are drvPath-identical to `origin/main`; only `fdbserver` rebuilds. An existing
core sim (`tests/fast/CycleTest.toml`), which exercises the recruitment/recovery path the always-on
`WorkerInterface`/`ServerDBInfo` additions touch, still passes clean and bit-identical same-seed on 101/202.

### Not measured / open

- **No frontier rate.** Three seeds, and 202/303 were chosen because they had failed. This is a pass/fail of
  the fix on selected seeds, not a success rate over seeds sampled as distinct problems.
- **Dev build, not hermetic.** The gate ran on the incremental dev-shell `fdbserver` (same `FDB_CMAKE_FLAGS`),
  not the hermetic `nix build .#fdbserver` that AGENTS names as the gate build. CI runs the hermetic build.
- **NetphysServer regressed-mode, open question.** The `unknown_error(4000)` that broke `NetphysServer` under
  churn at 202/303 is eliminated, but it still fails there, now reaching its own `ASSERT(ok && feedSeen)` at
  `NetphysServer.cpp:596` with `OutcomesOk` false (`feedSeen` true): a `rebacApply` transaction hits a
  transaction error other than 1020/1101 (the exact code behind `O0="error"` was not identified) that
  NetphysCore's single-shot terminal catch returns as `OUT_ERR` (previously fatal 4000), which NetphysServer's
  outcome check rejects. NetphysServer already failed at these seeds before this change. Whether `rebacApply`
  should retry that error is a separate NetphysCore/NetphysServer question, not settled here.
- **CI does not run this gate.** `guestrv.yml` (a manual gate) enumerates only the FlowRVStore tomls;
  `IslandAuthorityGate.toml` / `-control.toml` are not wired into any workflow, so the gate is local-only.

### Grader fixes (frontier-learning discipline)

- Added **before** the run: the gate's hard `ASSERT(verified)`, because `check()` returning false did not fail
  the simulator run on its own, so the planted control could not discriminate.
- Dropped **after** the run (post-hoc, recorded here): a `NetphysServer`-goes-green repair control added
  mid-work. Its premise — that NetphysServer's only churn-seed failure was the Seam-A bug — was disproven by
  the run (it has the orthogonal `:596` failure above), so it is not a valid pass gate. It is reported as a
  finding instead.
- Amended **after** the run (recorded here): the no-crash-loop criterion was pre-registered as
  `Start == 1 + Halted`; seed 101 restarts once on a clean fence, so it was corrected to
  `Start == 1 + Fenced + Halted` (a fence is the lease protocol's clean terminal). `IslandAuthority_Error == 0`
  holds under either form and is the substantive anti-crash signal.
