# VR Garrison SNS — RESUME (parked 2026-12-15)

Parked into the repo so the work resumes from any machine (operator was booting into Windows). Everything
needed to continue is committed here — the plan, the decisions, the code, and the next step. Nothing
required lives only in an agent's memory or in `/home`.

## Where the work is

- **Repo:** `V-Sekai-fire/datasource-foundationdb-layers` (the FDB 8.0 fork; it already holds netphysd).
  This repo is now the **full-stack VR Garrison SNS monorepo**.
- **Branch:** `main`. The operator had `dev/godot-mainloop-guestrv` (the whole monorepo consolidation **plus**
  the Godot-as-GuestRV first slice) merged into `main` on 2026-12-15 and kept only `main`.
- **The full plan:** [`PLAN.md`](./PLAN.md) beside this file (the VR Garrison SNS AGENTS.md: context, the
  29 locked decisions, Step 0, the backlog). The sections below are the delta since that plan plus the
  live state.
- Staging clone on the drive (if resuming on this same Linux desk): `/mnt/fire/5-repository/fdb-monorepo`.
  On another machine, just clone `main`.

## Monorepo layout (vendored with git-subrepo)

- `engine/` ← `V-Sekai-fire/godot-4-8-stable@dev/4-8-main` (Godot 4.8 base)
- `client/` ← `hidama-cube-sandbox` (+ the grab/drag Phase-1 port folded in)
- `guests/avbd` ← `interactor-avbd-guest`, `guests/lean` ← `interactor-lean-guest`
- `hidama-design/` ← `hidama-netphysd` (FDB already has `design/`, hence this name)
- `tools/cua-driver` ← `interactor-cua-driver`
- `packaging/fly/garrison-bench` — the fly deploy config, folded in
- CI (`.github/workflows/format.yml`, `tidy.yml`) skips all vendored trees incl. `engine/`.
- The build fileset (`flake.nix`) excludes the vendored trees, so `fdbserver`/`libfdb_c` derivation hashes
  stay steady against the base repo (Cachix can serve them; no 300 MB engine copy into the build).

## DONE (committed, merged into `main`)

1. Monorepo consolidation (the subrepo clones + fold-ins + CI skips above).
2. Dev shell gained the **pinned LLVM-21** rv64imac guest toolchain (clang-unwrapped + lld + bintools,
   PATH-prepended) — hermetic guest builds, the `interactor-*-guest` flake pattern.
3. **First slice — the Godot main loop as a GuestRV guest, live-migratable from the Tuple layer:**
   - `fdbserver/workloads/guests/godot_mainloop_guest.c` (+ `.elf`, built rv64imac in the dev shell).
     Stateless across ticks: each frame reads `(tick, accumulator)` from the Tuple keys
     `("godot","mainloop",...)` via op31, advances a fixed-timestep integer-µs accumulator (the
     deterministic kernel of `MainTimerSync::advance`), stages via op30, commits under an owner-key lease
     via op32. A fresh interpreter resumes from the tuple keys alone = the live-migration property.
   - `fdbserver/workloads/FlowRVStoreGodotMainLoop.toml` — node A, then a **fresh** node B on one cluster
     (`clearAfterTest = false` keeps the keyspace); node B reporting `128 = 2*BUDGET` proves it resumed
     from FDB. No host change to `FlowRVStore.cpp` needed.
   - `...GodotMainLoop-control.toml` + `godot_mainloop_noresume_guest.elf` — the planted control that
     **must fail** (NO_RESUME guest reports 64, not 128).

## GATE — passed 2026-12-15 (the slice's "done" gate)

**The BUGGIFY determinism gate passed** at `7605721`, with the guest ELFs committed there and
`/nix/store/4slsazihakfkml0z8rk52ws661bbzjas-foundationdb-vsekai-fdbserver-8.0.1` (`.#fdbserver`, built
before the guest commit; the guest needs no host change, op 32 included). Each run was `-b on`:

| Run | Seed | Exit | Unseed | Reports (node A, node B) | SevError |
|---|---|---|---|---|---|
| gate, twice | 101 | 0, 0 | 62614, 62614 | 64, 128 | 0 |
| gate, twice | 202 | 0, 0 | 51052, 51052 | 64, 128 | 0 |
| gate, twice | 303 | 0, 0 | 96734, 96734 | 64, 128 | 0 |
| control | 101 | 1 | 44484 | 64, 64 (expect 128) | 6 |
| control | 202 | 1 | 98527 | 64, 64 (expect 128) | 6 |

Every run traced `FlowRVStoreGuestLoaded` for its ELF and no `FlowRVStoreGuestLoadFailed` (a failed load
falls back to the embedded guest, so check this before trusting a result); the only `fork` in the traces is
the `max_forked_process_output` knob. A run takes about 11 s. To re-run, the steps were:

1. Build `fdbserver` hermetically (it is not in Cachix, so it is a ~40 min gcc-16 compile):
   ```
   nix build --extra-experimental-features 'nix-command flakes' .#fdbserver -o result-fdbserver
   ```
   Run it as a background/systemd oneshot, not foreground. (The `nix develop` + `ninja -C build fdbserver`
   fast path currently trips boost's B2 bootstrap — it pulls `windres` and tries a Windows resource link;
   the hermetic `nix build` applies the `postPatch` that fixes this, so use the hermetic build for now.)
2. Run the gate twice per seed, across seeds:
   ```
   result-fdbserver/bin/fdbserver -r simulation \
     -f fdbserver/workloads/FlowRVStoreGodotMainLoop.toml -s <seed> -b on
   ```
   (Ensure `godot_mainloop_guest.elf` is where the run resolves `guestElf` — a bare filename, so match how
   `FlowRVStoreByteSmoke.toml` is run; copy the `.elf` beside the run CWD if needed.)
   **Pass =** fork-free, **bit-identical `Unseed`** on same-seed runs, node A reports 64 and node B reports
   128, no `SevError`. Then run `...-control.toml` and confirm it **fails** (node B reports 64 ≠ 128).

## NEAR-FUTURE — the real engine-guest architecture (decided 2026-12-15, not yet built)

The tick slice above touches only the tick/accumulator Tuple keys. Running the *actual* Godot engine as a
guest needs its inputs (args + filesystem) in the Tuple layer too. Decided this session:

- **Envelope = OCI image/artifact format** (`architecture: riscv64`): the image **config** carries the
  program arguments (`Cmd`/`Entrypoint`/`Env`/`WorkingDir`); blobs are content-addressed. Standard,
  buildable with `nix dockerTools`/buildah, distributable via any registry, inspectable with skopeo. This
  is the runwasi pattern (reuse the OCI image/distribution machinery for a non-Linux execution target).
- **Rootfs = a read-only EROFS block image** (the block-addressable, random-access, immutable format
  containerd/nydus use for lazy block-pull; SquashFS the older alternative) — **not** a host-emulated
  mutable POSIX filesystem (the least reliable model). **Stored as fixed-size, content-addressed blocks
  in FDB** via the in-tree `FdbChunkStore` (`contrib/fz/src/casync/casync_fdb.h`, digest-keyed under
  subspace 0x40, SHA-512/256). A migrating node fetches **only the blocks it touches, on demand**.
  (Operator principle: blob/block storage is more reliable than a filesystem.)
- **ABI = a deterministic Linux riscv64 syscall subset** (the *design* of FreeBSD's linuxulator — a
  Linux-syscall translation layer — **not** FreeBSD code, which is kernel-backed and nondeterministic).
  The interpreter services standard Linux syscalls (`openat`/`read`/`close`/`mmap`/`brk`/`clock_gettime`/
  `getrandom`/`exit_group`), so guests are ordinary static Linux riscv64 binaries and OCI riscv64 images
  genuinely run. Plus a **small custom surface** (a `/dev/fdb`-style device or a private-range syscall)
  for the FDB Tuple-layer authority/commit — the one thing Linux has no syscall for. In-house precedent:
  libriscv/rvlinux (the `lean4-riscv-guest` skill) already run riscv64 Linux ELFs under syscall emulation.
- **OCI scope = image/artifact format only, NOT the OCI runtime spec** (no namespaces/cgroups/jails —
  that is a Linux-kernel contract GuestRV has no kernel for, and it fights the minimal-host rule + the
  determinism gate).
- **Determinism (the BUGGIFY gate):** every syscall routes through Sim2 (sim clock, seeded RNG, arena
  mmap, FDB-backed reads). **Godot is built single-threaded** (operator-confirmed), so there is no
  `clone`/`futex` scheduling to make deterministic for the first real engine slice — the single-hart
  interpreter + this syscall subset is bit-deterministic as-is. A deterministic cooperative scheduler
  (green threads, futex-as-yield) is only needed if a later slice ever wants a multithreaded guest.
  **Prototype this syscall-subset determinism (two same-seed runs, identical `Unseed`) before committing.**

Rejected along the way: casync-as-envelope (chunks a blob, doesn't model args, less standard); a
host-emulated mutable POSIX filesystem (least reliable); the full OCI runtime spec.

## Standing constraints (do not drift)

- Author **and** committer: `K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>` (public repo — the
  GitHub noreply address, never a private email). Sentence-case imperative subjects; **no** conventional/
  component prefixes; **no AI/Claude attribution lines** (repo AGENTS.md overrides any session reminder).
- Push over an **OpenBao-minted GitHub App token** (`bao-mint-github --owner V-Sekai-fire --token-only`),
  embedded as `x-access-token` in the push URL; **never paste/print the token**; redact `://[^@]*@`.
- **`main` requires a PR** (merge commits only, through the merge queue). Agents merge only when the operator
  asks (he asked on 2026-12-15 to fold this branch in). Branches are review surfaces.
- The drive `/mnt/fire` travels (ZFS pool `FIRE202610` on a removable disk) — nothing the work needs may
  live only off it, which is why this is parked in the repo.
- `nix develop` / `nix build` / the BUGGIFY gate are the only gates (decision 11). Long builds as
  background/systemd oneshots.
