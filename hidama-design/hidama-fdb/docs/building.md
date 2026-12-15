# Building and running hidama

How to build the engine, add a simulation workload, run the determinism gate, and push. The design is
in [`hidama-design.md`](hidama-design.md), which also carries the roadmap (its "Next steps").

## The fork
The FDB client and source is **`V-Sekai-fire/datasource-foundationdb`** on **FoundationDB 8.0**. 8.0
removes the actor compiler — Flow actors are C++20 coroutines, so the build needs no C# toolchain and no
mono. Checkout: `/mnt/fire/1-transport/meshing-pen/6-datasource/foundationdb`. The Nix flake builds
`.#libfdb_c`.

## Build (8.0)
gcc 16 (`-fcoroutines`; clang 21 drops the flag `FindCoroutines` needs), boost 1.89, and a Linux
dotnet-9 for vexillographer:

    nix-shell -p gcc cmake ninja pkg-config openssl lz4 zlib jemalloc toml11 msgpack-cxx fmt boost \
      dotnet-sdk_9 'python3.withPackages(ps:[ps.jinja2 ps.markupsafe])'
    ninja -C <build> fdbserver

Or the Nix flake. `-DWITH_ROCKSDB=OFF` keeps the build small.

## Add a simulation workload
A C++20-coroutine `TestWorkload` at `fdbserver/workloads/<Name>.cpp`:

- end with `WorkloadFactory<T> factory(UntrustedMode::False);` and a `static constexpr auto NAME`,
- include `fdbclient/NativeAPI.h` and `fdbserver/tester/workloads.h` (no `actorcompiler.h`),
- `fdb_find_sources` auto-globs `workloads/*.cpp`, so no reconfigure.

Run: `fdbserver -r simulation -f <toml> -s <seed> -b on`, with the toml `testName` equal to the
workload's `NAME`. See [`sim/run_sim.sh`](sim/run_sim.sh).

## Guest ELFs
A guest is a freestanding RV64I program built with the **unwrapped** clang (the Nix cc-wrapper injects an
x86 `-fzero-call-used-regs` flag that riscv64 rejects):

    nix-shell -p llvmPackages.clang-unwrapped lld
    clang --target=riscv64 -march=rv64i -mabi=lp64 -nostdlib -static -fuse-ld=lld -O2 guest.c -o guest.elf

## Resume notes
- Long builds run as systemd user oneshots; this desk's shell kills foreground commands at 120 s.
- **GitHub push:** via the OpenBao `github/` engine — cert login on `:8200` (client cert and key at
  `%USERPROFILE%\.bao-creds\<machine>\` on the Windows side), then
  `bao-fdb read github/token org_name=V-Sekai-fire`. Push via plain git, not the rfds `mix` tooling (it
  auto-stamps attribution). `main` is protected — land through a pull request.
- The fork's CI runs `format.yml` (clang-format, `UseTab: ForIndentation`, 120 columns) and `tidy.yml`
  (clang-tidy); code must pass both.

## Conventions
- Atomic commits: one concern, sentence-case subject, no `feat:`/`fix:` prefix, no Claude attribution.
- Full descriptive names, no abbreviations; explicit types, no `auto` (the FDB-mandated
  `static constexpr auto NAME` is the one exception).
- About 3% comment density, why-not-what.
- TDD, red first. Durations as ISO 8601 (`PT30M`).
- Tests use a throwaway fdbserver — never `weftspun-fdb` (port 4700, which backs OpenBao).
- The determinism gate is `fdbserver -r simulation -b on`: fork-free and double-run bit-identical Unseed.
