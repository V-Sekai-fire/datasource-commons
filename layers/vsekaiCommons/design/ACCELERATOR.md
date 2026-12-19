# StableHLO on the GPU: a recruited accelerator role (v1)

**Status:** Draft · **Contributors:** K. S. Ernest (iFire) Lee; V-Sekai

This note proposes how the cluster runs StableHLO on a GPU, as a role the cluster controller recruits. Nothing
here is built yet; the parts it reuses are named with the repository and file they live in, so each claim can
be checked against the code. The role's code is planned for `fdbserver/accelerator/`.

## Objective

Run StableHLO modules on a GPU from inside the cluster, as a role the cluster controller recruits,
with jobs, modules, tensors and results kept in the FDB keyspace. The role must behave
deterministically under the Sim2 simulator, so the BUGGIFY gate in `AGENTS.md` applies to it like any
other fork role. It must not put GPU work, GPU failures or GPU latency into the transaction path.

## Background

The fork already recruits a role of its own: `IslandAuthority` (`fdbserver/islandauthority/`, a singleton
behind a knob that defaults to off, published in `ServerDBInfo`). It placed the role without adding a
`ProcessClass`, because that enum is serialized to clients (`fdbserver/core/ProcessClassRecruitment.cpp`).
This design follows the same pattern.

The StableHLO executor already exists, outside this repository, in `V-Sekai-fire/contract-ggml-rd-guest`
(last checked at `c40199b85b`):

- `guest/pjrt-rd` is a PJRT C API plugin (OpenXLA's `pjrt_c_api.h`, API 0.117, unchanged) whose only
  device is ggml-rd. It is linked into the program, so `GetPjrtApi()` is a plain function call, not a
  `dlopen`. `stablehlo.cpp` lowers 33 StableHLO ops plus `call` to a ggml graph. Valid StableHLO
  outside that list is refused with `UNIMPLEMENTED`; malformed text is refused with `INVALID_ARGUMENT`.
- `guest/ggml-rd` is a ggml backend whose kernels are emitted from Lean (`lean/Ggml`) to Slang, then by
  `slangc` to two targets: SPIR-V for the GPU, and C++ for a CPU fallback (`rd_cpu.cpp`) that walks
  each kernel's grid one thread after another. It reaches the GPU through one interface,
  `rdc::Device` (`rd_compute.h`). That interface has two hosts today: Godot's RenderingDevice, and
  WebGPU (`web/rd_compute_web.cpp`).
- Its bar is bit equality with XLA's CPU backend. On the RTX 4090, 66 of 74 StableHLO cases are
  bit-equal. The other 8 are listed with the measured cause (XLA CPU's summation and dot trees) in
  `guest/pjrt-rd/STABLEHLO.md`. The list may only shrink.

The workspace has also fixed some choices for StableHLO (skill `llm-mlops-workflows`,
`references/stablehlo-and-cloud-accelerators.md`):

- We emit the StableHLO ourselves.
- Executors are PJRT.
- IREE is allowed.
- A numeric gap is reported with its op and its cause, never hidden behind a tolerance.

The desk this is planned on has an RTX 4090 and an RTX 3090. Both are local, so no bhyve passthrough
is needed. The repository's pinned nixpkgs (`e713fda5ec`) carries `jax-cuda12-pjrt` 0.12.0.1. That is
the same JAX version that produced pjrt-rd's reference cases.

## Requirements

1. **No coupling to the transaction path.** No GPU call runs in a commit proxy, resolver, TLog,
   storage server, GRV proxy or the cluster controller. With the knob off, the cluster recruits
   nothing and behaves byte-for-byte as before. With it on, a hung or crashed GPU affects accelerator
   jobs only.
2. **Never block the network thread.** Every PJRT call runs off the Flow network thread. A
   `SlowTask` over 1 ms caused by the role counts as a bug.
3. **Deterministic under Sim2.** Two runs with the same seed print the same `Unseed`, with process
   kills and BUGGIFY on. Each job's result bytes are a pure function of (module digest, input
   digests, executor identity).
4. **Exactly one visible result per job,** across role death, re-recruitment and
   `commit_unknown_result`. Running the same job twice is allowed and harmless.
5. **Same bytes on the GPU and in simulation.** For every case the off-simulator probe marks
   bit-equal, the GPU and the CPU fallback produce identical bytes. The executor identity records the
   kernel table digest, so results from different kernels are never mixed.
6. **Placement on GPU processes only,** pinned to one card by UUID. A process without a GPU is never
   chosen.
7. **Bounded sizes.** At Level 1, a job's inputs and outputs together stay at or under
   `ACCELERATOR_MAX_JOB_BYTES` (default 8 MiB, under FDB's 10 MB transaction limit). Larger jobs are
   refused at enqueue time, not truncated.

## Design overview

```
 client txn ──enqueue──▶ [keyspace: module/ tensor/ job/ result/]
                                   ▲              │ watch + claim (epoch-fenced)
                                   │ commit       ▼
                         Accelerator role (recruited; locality accelerator=<GPU UUID>)
                            │ Future<> via ThreadReturnPromise
                            ▼
                  one executor thread per device
                  PJRT C API ──▶ pjrt-rd ──▶ ggml-rd ──▶ rdc::Device
                                                          ├─ Vulkan host (new, real runs)
                                                          └─ CPU fallback (slangc cpp; Sim2)
```

Terms:

- *Module*: StableHLO text, content-addressed by SHA-256.
- *Executor identity*: the plugin name, the pjrt-rd commit, the ggml-rd kernel table digest, and the
  device kind. The device kind is `cpu-twin` or `vulkan:<device name>/<driver version>`.
- *Twin*: the CPU fallback running the same kernels as the GPU.

## Detailed design

### The role and where it runs

The role is `AcceleratorRole` in `fdbserver/accelerator/`. Its interface, `AcceleratorInterface`
(waitFailure, halt, status), is published in `ServerDBInfo.accelerator`. It is recruited as a singleton
through `SingletonRoles.h`, following `IslandAuthoritySingleton`, and gated by `ENABLE_ACCELERATOR`
(default `false`, not buggified).

Placement uses a process locality, not a process class. In `ProcessClassRecruitment.cpp` the fitness
is `NeverAssign` unless the worker's locality carries the key `accelerator`. The operator starts the
GPU process with `--locality-accelerator=GPU-<uuid>`, and the role opens only that card (for Vulkan,
the physical device whose UUID matches). This leaves the client-serialized `ProcessClass` unchanged.
Run such a process with no other roles (class `stateless`, or a dedicated host): a crash inside the
GPU driver kills the whole process, and it should take nothing else down with it.

Level 3 turns the singleton into a set, one role per accelerator locality, each claiming disjoint jobs.
The fork has no recruitment of a role set yet (no process class, no cluster-controller support), so that work belongs to
that level.

### Executor: PJRT C API over pjrt-rd

The role sees one thing: a `const PJRT_Api*`. Behind it, by `ACCELERATOR_PLUGIN`:

- **`pjrt-rd`** (default, deterministic): linked into fdbserver. `pjrt_rd::attach()` is given a ggml-rd
  backend over one of two `rdc::Device` hosts:
  - **Vulkan** (real clusters): a third implementation of `rd_compute.h`, written against Vulkan
    compute directly (volk + the same SPIR-V table that `kernels/ggml/gen.sh` embeds). It belongs in
    `contract-ggml-rd-guest` next to the WebGPU host, so the Godot, web and FDB hosts stay one
    interface. The sin and cos kernels need Vulkan `Float64` and `Int64`; the role refuses a device
    without them at startup, not at the first job.
  - **CPU twin** (simulation, and a fallback with no GPU): ggml-rd's `rd_cpu.cpp` path. It is
    single-threaded and walks the grid in order, so it is deterministic by construction.
- **`xla-cuda`** (opt-in, off the determinism bar): XLA's CUDA PJRT plugin from `jax-cuda12-pjrt`,
  loaded with `dlopen`. cuBLAS and autotuning choose their own summation order, so its results carry
  their own executor identity and never satisfy a job that asks for a deterministic executor. It is
  there for throughput and as a cross-check, not as the reference.

Compile once per (module digest, executor identity). The `PJRT_LoadedExecutable` is cached in an LRU
bounded by `ACCELERATOR_EXECUTABLE_CACHE`. Lowering is host work, but it can take milliseconds on a
large module, so it runs on the executor thread too.

### Threading

pjrt-rd's one device is not documented as thread-safe, so each device gets one executor thread, and
the PJRT client is touched only from that thread. Following the RocksDB storage engine
(`KeyValueStoreRocksDB.cpp`):

- Real clusters use `createGenericThreadPool()`.
- Sim2 uses `CoroThreadPool::createThreadPool()`. The work runs as a coroutine in simulated time, and
  the role adds a BUGGIFY'd simulated latency, so timing varies across seeds while the bytes do not.

Results come back through `ThreadReturnPromise`. Cancelling a job's Flow actor marks the job cancelled.
It does not abort a dispatch already in flight: PJRT has no cancellation that pjrt-rd implements. The
result of a cancelled job is dropped before the commit.

### Keyspace

The subspace is `\x02accel` (tuple-encoded, set by knob). All keys are under it:

| Key | Value |
|---|---|
| `module/<sha256>/<chunk>` | StableHLO text, ≤64 KiB chunks (the `seed` asset layout) |
| `tensor/<sha256>/<chunk>` | raw little-endian tensor bytes, ≤64 KiB chunks |
| `job/<versionstamp>` | module digest, input tensor digests and shapes, wanted executor class (`deterministic` or `any`) |
| `claim/<versionstamp>` | role epoch and claim version |
| `result/<module>/<inputs-digest>/<executor-id>` | output tensor digests and shapes, or an error code (`UNIMPLEMENTED`, `INVALID_ARGUMENT`, device failure) |
| `done/<versionstamp>` | the result key, written in the same transaction that clears `job/` and `claim/` |

Each step and why it is safe:

- **Enqueue:** the client writes the job and touches a watch key, in one transaction.
- **Claim:** the role watches the key, then claims the oldest unclaimed job in a transaction that
  checks the role's epoch. The epoch comes from recruitment and is fenced the way `NetphysLease.h`
  fences island leases, so a stale role cannot commit after its successor claims.
- **Memoize:** before running a job, the role reads `result/` for its key. A deterministic executor
  gives the same bytes for the same key, so a hit is reused without running the GPU. This is also what
  makes a re-run after a crash, or after `commit_unknown_result`, harmless.
- **Commit:** the role writes the output tensors, `result/` and `done/`, and clears `job/` and
  `claim/`, in one transaction. A conflict means another epoch finished the job; the role drops its
  copy.
- **Error:** an error result is final for a deterministic executor (the same module fails the same
  way). A device failure is not final: the claim is released and retried after `ACCELERATOR_RETRY_DELAY`.

Every read is key-ordered and every container iterated is a `std::vector`, as the fork's determinism
rules require.

### Failure handling

- **Device lost** (Vulkan `VK_ERROR_DEVICE_LOST`, plugin error): the role reports it in status, releases
  its claim and halts. The cluster controller recruits again; with one GPU process that is the same
  process after it reopens the device.
- **Process crash:** the singleton is recruited again, and the claim's epoch fences the dead one.
- **Hang:** a dispatch that exceeds `ACCELERATOR_DISPATCH_TIMEOUT` is reported and the role halts.
  Flow cannot interrupt the GPU queue, so the process may need a restart. This is part of why the
  process should host nothing else.

## Alternatives considered

| Criterion | pjrt-rd in the role (chosen) | XLA CUDA PJRT only | IREE AOT (`.vmfb`) | pjrt-rd in a FlowRV guest | GPU in storage servers |
|---|---|---|---|---|---|
| Deterministic, same bytes in Sim2 | yes, CPU twin of the same kernels | no (cuBLAS order, autotuning) | run-to-run only, no CPU twin of its kernels | yes | n/a |
| Bit-equal to XLA CPU (66/74 today) | yes | no | not measured | yes | n/a |
| Isolation from commits | dedicated process | dedicated process | dedicated process | dedicated process | none |
| New code | Vulkan `rdc::Device`, role, keyspace | role, keyspace | role, keyspace, compiler in pipeline | + the godot-sandbox syscall ABI on FlowRV ECALLs | |
| Op coverage | 33 ops (grows) | all of StableHLO | all of StableHLO | 33 ops | |

- **XLA CUDA PJRT as the default:** the fastest to stand up and complete in coverage. But XLA's GPU
  kernels choose their own reduction order and autotune by timing, so the bytes cannot be reproduced
  in simulation, and Requirement 3 fails for anything non-trivial. It stays as the opt-in `xla-cuda`
  plugin.
- **IREE ahead-of-time:** the compiled `.vmfb` is a fixed artifact, which is attractive. But it brings
  its own kernels with no CPU twin under our control, so simulation would need a second
  implementation to agree with it. That is the parallel path the determinism gate is meant to avoid.
  It can come back as a plugin if a PJRT surface for it is wanted.
- **pjrt-rd inside a FlowRV guest:** this is closest to the fork's "logic in the guest" model. But
  ggml-rd speaks the godot-sandbox syscall ABI (`api.hpp`, `::RID`), not FlowRV's ECALLs. Bridging it
  is a project of its own, and the sandbox buys little here, because the GPU driver runs in the host
  in either case. It is the right follow-on if untrusted modules are ever accepted.
- **Running inside storage servers, "near the data":** this puts GPU faults and stalls into durability
  and read latency, for small tensors that fit in one transaction anyway. Rejected by Requirement 1.

## Testing considerations

- **Simulation gate** (`fdbserver/workloads/AcceleratorGate.{cpp,toml}`): enqueue jobs over a set of
  StableHLO cases taken from `gen_stablehlo_cases.py`, with the expected output digests baked in. Run
  with attrition and BUGGIFY. The gate requires all of the following:
  - every job has exactly one `done/` entry;
  - every result digest equals the expected one;
  - the same seed run twice gives the same `Unseed`.

  It runs across seeds, per the determinism gate. The planted control is `AcceleratorGate-control.toml`,
  which runs the same jobs with the `max`/`min` kernels swapped (the control pjrt-rd already uses) and
  must fail on digests.
- **Off-simulator probe** (`fdbserver/accelerator/tools/accelerator_probe`, wired in three places like
  a netphys tool): the full StableHLO case suite on the 4090 through the Vulkan host and through the CPU
  twin. Every output must be bit-equal between the two, and with XLA CPU except the `XFAIL` list. Its
  controls:
  - a case pointed at the wrong kernel must fail;
  - an `XFAIL` case that turns bit-equal must fail, so the list only shrinks.
- **Unit tests** in `fdbserver_core_test`: the keyspace codec (chunking, digests, versionstamp order),
  and the epoch fence refusing a stale commit.

## Observability/supportability considerations

- A `AcceleratorMetrics` trace event every `ACCELERATOR_METRICS_INTERVAL`, with:
  - jobs claimed, done, failed and memoized;
  - executable cache hits;
  - upload, compute and download microseconds, split per job (ggml-rd already measures this
    with `GGML_RD_TIMESTAMPS`);
  - device memory used;
  - the executor identity.

  Keep each detail under 495 bytes; chunk the identity if it grows.
- Status JSON under the role: device name, driver, UUID, kernel table digest, queue depth, oldest
  job age.
- Errors in jobs are data in `result/`, not `SevError`. Only an invariant break (a second `done/` for
  one job, an epoch fence violated) is `SevError`.

## Rollout/migration considerations

- `ENABLE_ACCELERATOR` defaults to off, and there is no `ProcessClass` change. `ServerDBInfo` gains
  one `Optional<AcceleratorInterface>` appended at the end, as `islandAuthority` was. That struct
  is server-internal and protocol-versioned.
- The keyspace is ordinary user space under one prefix, so turning the role off leaves the data in
  place and clearing the prefix removes it.

### Levels

1. **Level 1:** the role, the keyspace and the CPU twin only. The simulation gate is green across seeds.
2. **Level 2:** the Vulkan `rdc::Device` in `contract-ggml-rd-guest`, plus the off-simulator probe on
   the 4090.
3. **Level 3:** a set of accelerator roles with disjoint claims, plus the opt-in `xla-cuda` plugin.

### Vendoring

Fetch `contract-ggml-rd-guest` in `flake.nix` at a pinned commit, as `.#godot-engine-source` is
fetched, and pass the path to CMake. The tree stays out of `contrib/`, so a re-pin is one hash, and
the kernel table digest that the executor identity records follows the pin.

## Open questions

1. Can pjrt-rd's one PJRT client serve one thread for its whole life, as assumed above? Or is it
   already safe to call from several threads?
2. Can the serial siblings that the CPU twin runs for kernels using group memory (`mul_mat`, the row
   kernels) be bit-equal to the GPU versions? `tests/ggml_rd_kernels` compares them with ggml-cpu, not
   with the GPU. Requirement 5 needs the GPU comparison.
3. The 8 `XFAIL` cases come from XLA CPU's reduction order. Should jobs be required to pin their sums
   (`tree_sum` in `gen_stablehlo_cases.py`), so that the bar is "bit-equal" with no exceptions?
