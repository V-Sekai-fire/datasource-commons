# Changelog

The frontier-learning record of iterative work on this fork: what was tried, whether the pre-registered
gate held, what was kept, and what was not measured.

## 2026-12-18 — rebacApply rejects out-of-range actions; a property test and planted mutants

### What was tried

Two reviews of the landed-1021 fix below. An adversarial read of the shipped change found a reachable hole:
`rebacApply` dispatched every action that is not GRAB/TAKE/STATE down the `else` → RELEASE branch, but
`detail::rebacLanded` returns `false` for any code outside `{0..3}`. So an out-of-range action committed down
the RELEASE path yet could never resolve its own landed 1021 — re-opening the exact double-apply this function
exists to prevent — and even with no fault it diverged the authority rows from netphysd's sim-side switch. It is
reachable from untrusted input: `netphysd_main.cpp:1895` decodes the action from a raw datagram byte and
intercepts only `== 4`, and `NetphysServer.cpp:477` discards `decodeRequest`'s range-check bool. The fix rejects
`action ∉ {GRAB..RELEASE}` with `OUT_DENIED` before any read or write — no new mode, and the `else` branch is now
exactly RELEASE, so the dispatch and `rebacLanded` agree.

Separately, the enumerated `rebac_differential` rows were generalized into a **property test** (the owner prefers
property testing): `fdbserver/netphys/tools/rebac_property.cpp` drives the real `rebacApply` over `MemTxn` on the
whole pre-state × action × player × commit-fault matrix drawn from the vendored (header-only) contract-witness-cpp
ladder, and checks each draw against a model written from the authority spec: full-model equality (outcome + rows
+ fault-consumption), clock-bumped-at-most-once, refusal-writes-nothing, and fault-independence of the committed
state, plus falsifiability lanes. The action draw spans `0..4`, so the out-of-range reject is a generated case.

### Pre-registered success (defined before the run)

`rebac_differential` row 11: an out-of-range action with a landed-1021 fault armed returns `OUT_DENIED`, writes
nothing, and the fault never fires. `rebac_property`: all properties hold and every falsifiability lane is found.
Two planted mutants of the 1021 resolve (drop the clock guard; disable the resolve) build only under
`-DNETPHYS_PLANT_REBAC=ON` (the FATAL_ERROR pattern-match is gated off an ordinary `ninja fdbserver` configure)
and **must fail** on a property, not a crash — asserted in `netphys.yml`.

### Result (kept)

All eleven `rebac_differential` rows pass and the planted control fires (exit 0). `rebac_property` passes 9/9
(doctest SUCCESS). Both mutants exit non-zero on a property failure. The vendored witness/doctest headers are
excluded from clang-format by a per-directory `.clang-format` (`DisableFormat: true`) under the netphys hidamaPath
and from clang-tidy in `tidy.yml`, so **the three library drvPaths stay byte-identical to origin/main** (Cachix
warm); verified. The earlier `.gitignore` path edit that had leaked into the library source is reverted, with the
real `/.lake/` rule moved to a nested `.gitignore` under `layers/` (excluded from the library fileset).

### Not measured / follow-ups (ranked, from the audit; out of scope here)

- **`NetphysHold.h::releaseLapsedHold` is a *live* RELEASE-style false report.** On a landed 1021 (prod seam) the
  caller re-invokes it next tick, re-reads the cleared hold and takes its `OUT_DENIED` branch, which — unlike the
  committed branch — never updates `island.authority[gid-1]`; `cubeFrame` then broadcasts the lapsed player still
  owning the cube at a stale clock until the next `rebacApply` overwrites it. Needs the same landed-resolve.
- **`NetphysLease.h::leaseTransfer` false-negative → stranded island.** A landed-1021 replay re-reads the new
  owner and returns `false`; the caller `continue`s and never brings the island up, so it is stranded until the
  lease TTL expires. `leaseClaim` has a mitigated epoch double-bump on the same path.
- **The host-stall "maybe-landed" hole** (`runToCompletion` abandoning a ≥5 s-stalled commit) is reachable with no
  1031 at all and cannot be fixed inside a coroutine — the caller must re-verify. See the note below.
- **Multi-fault retry sequences** (two successive 1021s; 1007 then 1021) have no gate; hand-traced correct under
  single-writer. **STATE's tag-2 stand-in value** is asserted by no gate (consistency only).

## 2026-12-18 — rebacApply resolves a landed commit (idempotent replay)

### What was tried

The retry loop added in the iteration below was **not idempotent**. `onError` retries `commit_unknown_result`
(1021), and that commit may already have landed. The blind replay then re-applied the write: a landed RELEASE
re-read the now-empty hold and returned **OUT_DENIED** (a committed release reported as failed — worse than the
`OUT_ERR` it replaced), and a landed GRAB/STATE double-bumped the clock to c+2. Review (the advisor) caught
this; the CHANGELOG line below claiming "the transient code no longer matters" was wrong precisely when that
code was 1021.

The fix mirrors the lease's `leaseCommitTick`: track `unknownResult` (set on 1021 only — 1021 is commit-only,
so `committedClock` is always set when we resolve) and on replay resolve a landed commit instead of
re-applying. The lease proves the landed commit is *ours* with its epoch fence; `rebacApply` has no fence, so
it recognises a landed commit when the clock reached our target (`committedClock == prevClock + 1`) **and** the
rows already match this action's post-state (`detail::rebacLanded`: GRAB holds and controls the player, TAKE
controls, STATE keeps control, RELEASE cleared both). When both hold it returns `OUT_COMMITTED` without
re-writing — no double-bump, no false DENY. 1031 (`timed_out`) is *not* in the set: no seam's `onError` retries
it (`MemTxn` throws it; the prod and Flow seams delegate to FDB's `on_error`, which does not retry it), so a
timed-out commit propagates rather than replaying here — matching the lease, which also makes 1031 terminal.

### Pre-registered success (defined before the run)

A new deterministic tool `fdbserver/netphys/tools/rebac_differential.cpp` drives the real `rebacApply` over
`MemTxn` with a `MemFaults`-armed **landed** 1021 on GRAB, RELEASE and STATE, plus a not-landed 1007 and a
1020. Success: GRAB/STATE landed-1021 commit with the clock at exactly c+1 (not c+2); RELEASE landed-1021
returns COMMITTED (not DENIED); 1007 replays once to COMMITTED; 1020 is CONFLICT; and a planted control
(asserting the wrong clock c+2) must fail in the same run. The tool exits non-zero on any miss and is wired
into CI (`netphys.yml`).

### Result (kept)

Fail-first confirmed on the pre-fix code: rows GRAB/STATE returned clock c+2 and RELEASE returned OUT_DENIED
(tool exit 1). With the fix all rows pass (clock c+1, RELEASE COMMITTED) and the planted control still fires
(exit 0). `NetphysServer` 101/202/303 stay green (`OutcomesOk == 1`, bit-identical same-seed `Unseed`); the
`lease_`/`route_`/`ghost_differential` tools and the IslandAuthority gate are unchanged; library drvPaths
unchanged; `clang-format-19` clean.

### Not measured / open

- **One writer per cube is assumed, not enforced, and no row measures concurrency.** The resolve is correct
  with one writer per cube (the island authority serialises rebacApply for a zone). Under genuine concurrency
  the resolve is NOT fully discriminating: for STATE and TAKE, `rebacLanded` (`controller == player`) equals
  the action's own precondition, so a *different* writer's clock bump that leaves `controller == player` would
  be credited to this request on the clock alone. Only RELEASE is discriminated by its hold row (precondition
  `holds == player` is disjoint from its post-state holds-absent); a GRAB re-grab by the holder is not. The
  `rebac_differential` rows are all single-writer; concurrency is unmeasured.
- **`NetphysHold.h::releaseLapsedHold` has the same single-shot `OUT_ERR` shape** rebacApply had. A later audit
  showed this is not benign but a *live* RELEASE-style false report (see the follow-ups in the section above);
  it needs the same idempotent resolve. Out of scope for this iteration.
- **The bug was live in simulation, and `NetphysServer` could not see it (grader flaw).** Seed 303 injects
  `commit_unknown_result` (~13 such events in the trace), and the `NetphysServer` `Unseed` shifted 13323 → 59452 when the
  fix took the resolve path instead of re-applying — i.e. a landed-1021 double-bump ran at 303 on the pre-fix
  code. `NetphysServer` still reported `OutcomesOk == 1` because its outcome check reads the Outcome, not the
  clock, so it never saw the double-bump. The `rebac_differential` clock assertions are what catch it. Both
  101/303 now run twice with bit-identical `Unseed` (51597, 59452).
- **MicroC proof of `rebacLanded`.** In `layers/vsekaiCommons/morton/lean/RebacLanded.lean` (Trust-Lean
  MicroC), `rebac_landed_spec` proves — over all inputs, with round-trip and per-action lemmas and only the
  standard Lean axioms — that the emitted C computes the hand-written `landedSpec` table. Two gaps, named:
  (a) the table's faithfulness to the authority model (`Authority.lean`) is NOT proved — it was verified by
  reading (the Lean item linking the two lake projects was skipped); (b) the emitted C is never compiled or
  diffed against `detail::rebacLanded` in NetphysCore.h, which is a hand transcription of the same table.
  Faithfulness caveat (found by reading `Authority.lean`): the predicate reads "landed OR already in that
  state" — strictly a *landed* test only for RELEASE; for GRAB/TAKE/STATE a never-landed commit can read as
  landed, which `rebac_differential` rows 8-9 and the clock guard (`clock == committedClock`) cover (a commit
  that did not land did not advance the clock).
- **The "maybe-landed, caller moved on" hole still exists one level up — via a host stall, not 1031.** An
  earlier draft of this note blamed a landed 1031; that was wrong. netphysd sets no `FDB_TR_OPTION_TIMEOUT`,
  so FDB code 1031 is never produced over the prod seam and the 1031 branches here are dead. The real path is
  `runToCompletion` (`NetphysDrive.h:74,88`): it abandons an in-flight commit coroutine after a ~5 s
  `epoll_wait` stall (or when the promise holds no value) and returns the caller's default **while the commit
  may still land**. No in-function retry runs on that path, so it cannot be fixed inside `rebacApply`; the
  caller must re-verify after a give-up. Pre-existing shape, not a regression; unmeasured.

## 2026-12-18 — rebacApply retries transients (fewer modes, no OUT_ERR)

### What was tried

The prior iteration left `NetphysServer` failing at 202/303 at its `:596` outcome check: a `rebacApply`
transaction error other than 1020/1101 reached NetphysCore's **single-shot** terminal catch and returned
`OUT_ERR`. `rebacApply` never implemented the `onError` replay loop its own doc contract (and the lease path)
prescribe. The fix wraps `rebacApply` in that loop: 1101 still propagates (cancellation), 1020 stays terminal
`OUT_CONFLICT` (the zero-forks proof, never routed through `onError`), and every other transaction error
(too_old/future_version/commit_unknown_result/timed_out) is replayed through `onError`. `OUT_ERR` is no longer
reachable, so `rebacApply`'s outcomes drop from four to three: COMMITTED, DENIED, CONFLICT.

### Pre-registered success (defined before the run)

`NetphysServer`, which failed at 202/303 with `OutcomesOk == 0` (the `OUT_ERR`), passes at 101/202/303 with
`OutcomesOk == 1`, two same-seed runs print a bit-identical `Unseed`, and no `SevError`. The 1020→CONFLICT
terminal path is unchanged. The `lease_`/`route_`/`ghost_differential` tools still pass with their planted
controls firing, and the IslandAuthority Level-1 gate stays green and deterministic. Before/after control: the
same seeds failed before this change (`OUT_ERR`).

### Result (kept)

All green. `NetphysServer` 101/202/303: exit 0, `OutcomesOk == 1`, `FeedSeen == 1`, bit-identical same-seed
`Unseed` (202 → 104/104, 303 → 13323/13323), no `SevError`. Differentials pass; IslandAuthority gate green
(202 → 30169/30169). `clang-format-19` clean; library drvPaths unchanged.

### Not measured / open

- **Deterministic retry unit** followed in the iteration above (`rebac_differential`, `MemFaults`-armed); the
  retry here was first proven only by `NetphysServer`'s before/after under churn.
- **conflict_probe not re-run.** It needs a live FDB cluster (CI-harness tool), so it was not run bare; the
  1020 terminal path it proves is untouched by this change.
- **The transient code was not pinned by number** (and this bit back: see the idempotent-replay iteration
  above — a blind replay of a landed 1021/1031 is itself a bug, now fixed and gated).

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
- **NetphysServer regressed-mode (RESOLVED by the next iteration above).** The `unknown_error(4000)` that broke
  `NetphysServer` under churn at 202/303 was eliminated by this iteration, but it still failed there, reaching
  its own `ASSERT(ok && feedSeen)` at `NetphysServer.cpp:596` with `OutcomesOk` false: a `rebacApply`
  transaction error other than 1020/1101 returned as `OUT_ERR` from NetphysCore's single-shot terminal catch,
  which NetphysServer's outcome check rejects. The follow-up iteration (above) gave `rebacApply` the `onError`
  replay loop, so those transients retry and NetphysServer now passes at 101/202/303.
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
