# Accelerators: StableHLO on the CPU and the GPU (v1)

**Status:** Draft · **Contributors:** K. S. Ernest (iFire) Lee; V-Sekai

The cluster runs StableHLO modules as a role the cluster controller recruits, on a CPU or a GPU. Jobs, modules,
tensors and results are FoundationDB keys, so a job is enqueued in a transaction and its result is read in one.
The role has two variants, `cpu` and `gpu`, built from the same kernel source, and a deterministic job gets the
same bytes from either. The role obeys the same determinism gate as everything else in this fork: bit-identical
replay under the simulator ([CORE.md](CORE.md)). None of it is built yet. Each part it reuses is named with the
repository and file it lives in, and the role's code is planned for `fdbserver/accelerator/`.

The role stays out of the transaction path. No accelerator work runs in a commit proxy, resolver, transaction
log, storage server, GRV proxy or the cluster controller. With the knob off, the cluster recruits nothing and
behaves as before. With it on, a hung or crashed device affects accelerator jobs only.

---

## What already exists

The executor is already written, outside this repository, in `V-Sekai-fire/contract-ggml-rd-guest` (checked at
`c40199b85b`). `guest/pjrt-rd` is a PJRT C API plugin (OpenXLA's `pjrt_c_api.h`, API 0.117, unchanged) whose
only device is ggml-rd. It is linked into its program, so `GetPjrtApi()` is a plain function call, not a
`dlopen`. `stablehlo.cpp` lowers 33 StableHLO ops and `call` to a ggml graph. Valid StableHLO outside that set
is refused with `UNIMPLEMENTED`, and malformed text with `INVALID_ARGUMENT`.

`guest/ggml-rd` is a ggml backend whose kernels are emitted from Lean (`lean/Ggml`) to Slang, then by `slangc`
to two targets: SPIR-V for the GPU, and C++ for the CPU (`rd_cpu.cpp`), which walks a kernel's grid one thread
after another. It reaches a device through one interface, `rdc::Device` (`rd_compute.h`). That interface has
two hosts today, Godot's RenderingDevice and WebGPU (`web/rd_compute_web.cpp`).

The plugin's bar is bit equality with XLA's CPU backend, and on the RTX 4090 it holds for 66 of 74 StableHLO
cases. The other 8 are listed, each with its measured cause (XLA CPU's summation and dot trees), in
`guest/pjrt-rd/STABLEHLO.md`, and that list may only shrink. The workspace's StableHLO rules apply here too: we
emit the StableHLO ourselves, executors are PJRT, IREE is allowed, and a numeric gap is reported with its op
and cause, never hidden behind a tolerance. The repository's pinned nixpkgs (`e713fda5ec`) carries
`jax-cuda12-pjrt` 0.12.0.1, the JAX that produced the plugin's reference cases.

## The role

The role is `AcceleratorRole`. Its interface, `AcceleratorInterface` (wait-failure, halt, status), is published
in `ServerDBInfo.accelerator`. It is recruited as a singleton through `SingletonRoles.h`, the way
`IslandAuthoritySingleton` is, and gated by the knob `ENABLE_ACCELERATOR`, which defaults to false and is not
buggified.

A process takes the role only when its operator declares a variant in its locality:

- `--locality-accelerator=cpu` runs the kernels on the process's own CPU threads.
- `--locality-accelerator=gpu:GPU-<uuid>` opens that one card and no other (for Vulkan, the physical device
  whose UUID matches).

Placement uses a locality, not a process class, because `ProcessClass` is serialized to clients;
`IslandAuthority` made the same choice (`ProcessClassRecruitment.cpp`). The fitness is `NeverAssign` without
the locality, `BestFit` for `gpu:` and `GoodFit` for `cpu`. The singleton therefore goes to a declared GPU.
When that process is gone, it falls back to a declared CPU process, and jobs keep their answers.

An accelerator process should hold no other role (class `stateless`, or a dedicated host). A crash in a GPU
driver kills the whole process, and the CPU variant saturates the cores it is given. Neither should take
anything else down with it.

## Executors

The role sees one `const PJRT_Api*`. Behind it is one of two families, chosen per job.

The `ggml-rd` family is the default and is deterministic. It is pjrt-rd linked into fdbserver, and
`pjrt_rd::attach()` gives it a ggml-rd backend over the variant's `rdc::Device` host:

- The CPU variant runs `rd_cpu.cpp`, the `slangc -target cpp` copy of every kernel; a kernel that uses group
  memory runs its serial sibling. Under the simulator it walks each grid one thread after another. In a cluster
  it spreads workgroups over `ACCELERATOR_CPU_THREADS` workers. That is the same arithmetic, with each
  workgroup writing disjoint output, so the bytes equal the serial walk. The probe checks this.
- The GPU variant runs a third `rdc::Device` host, after RenderingDevice and WebGPU, written against Vulkan
  compute (volk and the SPIR-V table `kernels/ggml/gen.sh` embeds). It belongs in `contract-ggml-rd-guest`, so
  every host stays one interface. The sine and cosine kernels need Vulkan `Float64` and `Int64`, and the role
  refuses a device without them at startup, not at the first job.

The `xla` family is opt-in. It is XLA's own PJRT plugins, loaded with `dlopen`, and it never runs under the
simulator. Its CPU variant, `xla-cpu`, is the PJRT runtime inside `jaxlib`. Find the shared object that exports
`GetPjrtApi`; it is not named `*pjrt*`. That runtime is the reference pjrt-rd's bit equality is measured
against, so running it in the cluster makes the comparison a job like any other. Its GPU variant, `xla-cuda`,
comes from `jax-cuda12-pjrt`. cuBLAS and autotuning choose their own order, so its results are keyed with the
device and never stand in for another executor's. The family exists for ops pjrt-rd does not lower yet, for
throughput, and as a cross-check.

A module compiles once per result identity, and the loaded executable is kept in an LRU bounded by
`ACCELERATOR_EXECUTABLE_CACHE`. Lowering can take milliseconds on a large module, so it runs on the executor
thread, never on the network thread.

## Threading and the simulator

pjrt-rd's device is not documented as thread-safe, so each device has one executor thread that owns its PJRT
client. The CPU variant's kernel workers are a separate pool beneath it. No PJRT call runs on the Flow network
thread, and a `SlowTask` over 1 ms traced to the role is a bug.

The pools follow the RocksDB storage engine (`KeyValueStoreRocksDB.cpp`): `createGenericThreadPool()` in a
cluster, and `CoroThreadPool::createThreadPool()` under the simulator. There the work runs as a coroutine in
simulated time with a buggified latency, so timing varies across seeds and the bytes do not. Results return
through `ThreadReturnPromise`. Cancelling a job's actor marks the job cancelled but cannot stop a dispatch in
flight, since pjrt-rd implements no cancellation, so the result of a cancelled job is dropped before commit.

## The keyspace

The role's keys live under one tuple-encoded prefix, `\x02accel`, set by a knob. Tensors and modules are
content-addressed and chunked at 64 KiB, the layout `seed` uses for the guest ELF.

| Key                                                 | Value                                                                                                                         |
| --------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------- |
| `module/<sha256>/<chunk>`                           | StableHLO text.                                                                                                               |
| `tensor/<sha256>/<chunk>`                           | Raw little-endian tensor bytes.                                                                                               |
| `job/<versionstamp>`                                | The module digest, input digests and shapes, the family (`ggml-rd` or `xla`), and an optional variant preference.             |
| `claim/<versionstamp>`                              | The claiming role's epoch and the claim version.                                                                              |
| `result/<module>/<inputs-digest>/<result-identity>` | Output digests and shapes, or an error (`UNIMPLEMENTED`, `INVALID_ARGUMENT`), with the device record.                         |
| `done/<versionstamp>`                               | The result key, written in the transaction that clears `job/` and `claim/`.                                                   |

A result identity names what produced the bytes. For the `ggml-rd` family it is the family, the pjrt-rd commit
and the kernel table digest, and it leaves out the variant on purpose: both variants give the same bytes, so
either can serve the result. For the `xla` family it adds the plugin build and the device, because XLA's CPU
and GPU kernels differ. A variant preference on a `ggml-rd` job is about speed, never correctness. The device
record (variant, device name, driver, UUID) is stored with the result as metadata, not as part of the key.

A client enqueues a job and touches a watch key in one transaction. The role watches that key and claims the
oldest unclaimed job in a transaction that checks its epoch. The epoch comes from recruitment and is fenced the
way `NetphysLease.h` fences island leases, so a stale role cannot commit after its successor claims. Before
running a job the role reads `result/` for its key, and a hit is reused whichever variant wrote it. That memo
is what makes re-running a job after a crash or a `commit_unknown_result` harmless. The role then writes the
outputs, `result/` and `done/`, and clears `job/` and `claim/`, all in one transaction. A conflict means
another epoch finished the job first, and the role drops its copy. An error result is final, because a
deterministic executor fails the same way twice. A device failure is not final: the claim is released and
retried after `ACCELERATOR_RETRY_DELAY`.

Every read is key-ordered and every container iterated is a `std::vector`, as the fork's determinism rules
require. Until large tensors move to a blob path, a job's inputs and outputs together are capped at
`ACCELERATOR_MAX_JOB_BYTES` (8 MiB, under the 10 MB transaction limit), and a larger job is refused at enqueue,
not truncated.

## Failure

A lost device (Vulkan `VK_ERROR_DEVICE_LOST`, or a plugin error) is reported in status, its claim is released,
and the role halts. The cluster controller recruits again, on the same GPU once it reopens the device or on a
declared CPU process, and the `ggml-rd` answers are the same either way. A crashed process is replaced the same
way, and the claim's epoch fences the dead one. A dispatch that runs past `ACCELERATOR_DISPATCH_TIMEOUT` is
reported and the role halts. Flow cannot interrupt a GPU queue, so the process may need a restart, which is one
more reason it should hold nothing else.

## A bit-exact GPU

This is the open problem the design rests on. Two bars are involved, and the role needs only the first. Bar A
is that the GPU variant gives the same bytes as the CPU variant. Both come from one Lean source, so every
difference is ours to remove and nothing in principle prevents it. Until it holds, results cannot be shared
across variants, and the simulator, which runs only the CPU variant, does not speak for the GPU. Bar B is that
both equal XLA CPU, the reference `contract-ggml-rd-guest` holds at 66 of 74. Its misses come from XLA CPU's
shape-dependent summation trees, and they do not block the role as long as bar A holds.

| Source of difference                                                                  | Status       | How it closes                                                                                                                                                                                                                                                                  |
| ------------------------------------------------------------------------------------- | ------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Transcendentals (the driver's `exp`, `log`, `sin`, `cos`, `rsqrt`)                    | Solved       | No driver builtin is called. The Lean polynomials (`ExactExpLog`, `ExactSinCos`, `ExactRsqrt`) are each swept over all 2^32 inputs, and a new op (`tanh`, `erf`, `power`) joins the same way.                                                                                  |
| Divide and square root (Vulkan allows 2.5 ulp, and a square root through its inverse) | Solved       | `ExactDivSqrt.lean` corrects the device's approximation to the correctly rounded value; `tests/exact_div_sqrt` proves it over all 2^32 patterns.                                                                                                                               |
| Fused multiply-add (the driver's compiler may fuse `a*b+c`, and so may the C++ one)   | Partial      | Every float op is `precise` (SPIR-V `NoContraction`, already in `Binary`, `UnaryMath`, `ExactDivSqrt` and `ExactExpLog`), a wanted fusion is an explicit `fma`, and the C++ copy builds with `-ffp-contract=off`. An audit of every emitted kernel is still owed.               |
| Reduction order (workgroup trees, subgroup ops, float atomics)                        | Open         | Each sum's tree is fixed in the Lean kernel (ggml-rd's 256 interleaved lanes), and the serial sibling computes that tree rather than a left-to-right loop. Subgroup arithmetic, float atomics and splits chosen at run time are excluded. The same holds for `mul_mat`'s K loop. |
| Denormals (flush-to-zero is per driver; the RTX 4090 flushes denormal products)       | Partial      | The kernel decides from the exponent bits, as `xla_compare` does, rather than trusting the device mode, and the role requests `VK_KHR_shader_float_controls` modes where offered and records them.                                                                              |
| NaN payloads and signed zeros                                                         | Partial      | Each kernel canonicalises NaN on output; signed zeros follow the `sign` composite.                                                                                                                                                                                             |
| Conversions (f32 to bf16, f32 to i32)                                                 | Open         | Rounding is integer arithmetic on the bit pattern (round to nearest even), never the driver's conversion.                                                                                                                                                                      |
| Matrix hardware (cooperative matrix, tensor cores, bf16 dot instructions)             | Excluded     | Not used by the `ggml-rd` family. A kernel that needs it belongs to the `xla` family or carries its own result identity.                                                                                                                                                        |
| A new driver or device (the SPIR-V is compiled again)                                 | Open         | The startup self-test below.                                                                                                                                                                                                                                                   |

No argument about SPIR-V survives a driver that compiles it differently, so a GPU role tests its device when it
starts. It runs every kernel in the table on fixed inputs, plus the stress cases (special values, subnormals,
both clamp edges), and compares each digest with the CPU variant's digest baked into the build. It serves
`ggml-rd` results only when all of them match. On a mismatch it reports the kernel and the device record and
serves nothing, unless `ACCELERATOR_ALLOW_INEXACT_GPU` is set, in which case it serves under an identity that
names the variant. Bar A thereby becomes a fact checked on each device and driver rather than a property
assumed of them.

A kernel is shown equal the way `exp`, `log`, `sin`, `cos` and `rsqrt` were. Write a host model of its
arithmetic from the Lean source. Sweep all 2^32 inputs for a unary op, or a special-value grid and random
inputs for a binary one. Run its stress case on the GPU. Keep a planted wrong kernel that must fail. For bar A
the comparison is the CPU variant's emitted C++ of the same kernel, and for bar B it is XLA. A kernel enters
the `ggml-rd` family only after it passes.

## Gates

The simulator gate, `AcceleratorGate`, enqueues jobs drawn from `gen_stablehlo_cases.py` with their expected
output digests baked in, and runs them with attrition and BUGGIFY across seeds. It passes when three things
hold: every job has exactly one `done/` entry, every result digest is the expected one, and the same seed run
twice prints the same `Unseed`. Its planted control, `AcceleratorGate-control.toml`, runs the same jobs with
the maximum and minimum kernels swapped (the control pjrt-rd already uses) and must fail on digests.

A failover gate runs the same jobs with one GPU process and one CPU process and kills the GPU process partway
through. Under the simulator both run the CPU kernels, so it tests the protocol: recruitment onto the CPU
process, the epoch fence, and memoized results reused. The bytes are left to the probe.

The probe, `accelerator_probe`, is wired in the three places a netphys tool is. It runs the StableHLO case
suite on four executors: the CPU variant serial, the CPU variant parallel, the GPU variant on the RTX 4090, and
`xla-cpu`. The first three must be bit-equal pairwise, and each must equal `xla-cpu` except on the `XFAIL`
list. Its controls are a case pointed at the wrong kernel, which must fail, and an `XFAIL` case that has become
bit-equal, which must also fail so the list only shrinks. Unit tests in `fdbserver_core_test` cover the
keyspace codec (chunking, digests, versionstamp order) and the epoch fence refusing a stale commit.

## Observability

The role emits an `AcceleratorMetrics` trace event every `ACCELERATOR_METRICS_INTERVAL`: jobs claimed, done,
failed and memoized; executable cache hits; upload, compute and download time per job (ggml-rd already splits
these under `GGML_RD_TIMESTAMPS`); device memory; and the result identity and device record. Each detail stays
under 495 bytes, and the identity is chunked if it grows. The role's status JSON carries the variant, device
name, driver, UUID, kernel table digest, queue depth and the age of the oldest job. A job's error is data in
`result/`, not a `SevError`; only a broken invariant, such as a second `done/` for one job or a violated epoch
fence, is `SevError`.

## Rollout

The knob defaults to off and `ProcessClass` is unchanged. `ServerDBInfo` gains one
`Optional<AcceleratorInterface>` appended at the end, as `islandAuthority` was, and that struct is internal to
the server and protocol-versioned. The keyspace is ordinary user space under one prefix, so turning the role
off leaves the data in place and clearing the prefix removes it. `contract-ggml-rd-guest` is fetched in
`flake.nix` at a pinned commit, as `.#godot-engine-source` is, and its path is passed to CMake. A re-pin is
then one hash, and the kernel table digest in each result identity follows it.

The work lands in three levels:

- Level 1 is the CPU variant, in a cluster and under the simulator, with the role and the keyspace. It is done
  when the simulator gate is green across seeds and the probe passes serial against parallel.
- Level 2 is the GPU variant with the Vulkan `rdc::Device`. It is done when the probe passes on the RTX 4090,
  the self-test holds, and the failover gate is green.
- Level 3 is a set of roles, CPU and GPU at once, with disjoint claims, plus the opt-in `xla-cpu` and
  `xla-cuda` plugins. The fork does not yet recruit a set of roles (no process class, no cluster-controller
  support), so that work belongs here.

## Alternatives

Four other shapes were weighed.

- XLA's plugins as the default would be quickest to stand up and complete in coverage. But XLA's CPU and GPU
  kernels differ from each other, its GPU kernels autotune by timing, and neither runs under the simulator, so
  neither variant could vouch for the other. They stay as the opt-in `xla` family.
- IREE compiled ahead of time gives a fixed `.vmfb` artifact, which is attractive. But it brings its own
  kernels for each target with no shared source between them, so the simulator would need a second
  implementation to agree with. That is the parallel path the determinism gate exists to prevent. It can return
  as a plugin if a PJRT surface for it is wanted.
- pjrt-rd inside a FlowRV guest is closest to this fork's logic-in-the-guest model. But ggml-rd speaks the
  godot-sandbox syscall ABI (`api.hpp`, `::RID`), not FlowRV's ECALLs. Bridging the two is a project of its
  own, and a sandbox buys little when the GPU driver runs in the host either way. It is the right follow-on if
  untrusted modules are ever accepted.
- Running inside storage servers, near the data, puts device faults and stalls into durability and read
  latency, for tensors small enough to fit in a transaction anyway. It breaks the rule that the role stays out
  of the transaction path.

## Risks and open questions

The design is not a measured result, and the first item decides whether it stands.

- Bar A is unproven for reductions. The serial siblings (`mul_mat`, the row kernels) are compared with ggml-cpu
  in `tests/ggml_rd_kernels`, not with the GPU, and nobody has yet checked that they compute the GPU's tree. If
  one does not, that kernel's results carry the variant in their identity until it is fixed. This is the first
  thing to measure.
- The parallel CPU walk is assumed equal to the serial walk because workgroups write disjoint output. A kernel
  that reads another workgroup's output within one dispatch would break that. The probe's
  serial-against-parallel pass is the check.
- pjrt-rd's PJRT client is assumed to live on one thread for its whole life. If it is already safe from several
  threads, the executor thread can become a pool.
- The `XFAIL` list comes from XLA CPU's reduction order. Requiring jobs to pin their sums (`tree_sum` in
  `gen_stablehlo_cases.py`) would make bar B bit-equal with no exceptions, at the cost of constraining the
  modules accepted.
- Coverage is 33 ops. Kimodo, qwen, dit and sconv still need `tanh`, `erf`, `gather`, `convolution` and
  run-time i32 arithmetic before they run on the `ggml-rd` family. Until then they need the `xla` family, which
  gives up bar A.

---

## Changelog

- v1 (Draft) — 2026-12-19: initial draft. A recruited accelerator role with CPU and GPU variants of one kernel
  source (pjrt-rd over ggml-rd), the keyspace and its epoch fence, the bit-exact GPU as the open problem, and
  the opt-in XLA plugins.
