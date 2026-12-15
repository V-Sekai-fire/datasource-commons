# AGENTS.md

Shared rules for every hidama repository: https://github.com/V-Sekai-fire/hidama-fdb/blob/main/AGENTS.md

## This repository

FlowRV, the deterministic RISC-V (RV64GC) interpreter that hidama runs its guests on. It holds `include/flowrv/FlowRV.h` (the interpreter, its ELF loader and the Linux-syscall bridge), `include/flowrv/IIoDriver.h` (the seam for clock, entropy and UDP) and the conformance gate `tests/conformance.cpp`. It has no FDB data.

This repository may include only its own files. It is header-only C++20 with no FoundationDB and no Flow. Consumers link `hidama::flowrv`.

### Publishing
Until the fork cut, this repository is published from V-Sekai-fire/datasource-foundationdb by `git subtree split` of the fork's hidama layout. The split tooling is `extract.py` and `sync.py` on the desk that holds the layout branch. A change made directly in this repository must also be made in that layout before the next sync, or the sync loses it. This repository has no merge queue and no required status checks.

### The layer rule
FlowRV includes only its own files. It is a component, not a layer, because it holds no relations.
Every file has exactly one owner row in `layers.tsv`, which hidama-netphysd holds. A layer owns whole relations, and a key stays (space, relation, key columns...).

### Checks
All three workflow jobs run on pull requests to `main` and on pushes to `main`. This is what CI runs, in order.

`test`:

    cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release
    cmake --build build
    ctest --test-dir build --output-on-failure
    sudo apt-get install -y clang-format-19
    git ls-files -z -- '*.c' '*.h' '*.cpp' '*.hpp' ':(exclude)third_party' | xargs -0 -r clang-format-19 -i
    git diff --exit-code

The conformance gate runs `guests/mjc_canary_guest.elf` on the syscall bridge alone and checks its N-body digest against the cross-host golden value, twice.

`account-names` keeps Windows account names out of the repository:

    git grep -n -I -i -E '([a-z]:|/mnt/[a-z])[\\/]+users[\\/]+[a-z0-9_]' -- .    # must print nothing

`reuse lint` (`.github/workflows/reuse.yml`):

    pipx run --spec reuse==6.3.0 reuse lint

### Generated files
`guests/float_smoke_guest.elf` and `guests/mjc_canary_guest.elf` are committed binaries. Never edit one by hand. Rebuild each from the `.c` file beside it, with the flags in that file's header comment (freestanding, static, `-ffp-contract=off`), and commit the source and the binary together.

### Vendored trees
None.
