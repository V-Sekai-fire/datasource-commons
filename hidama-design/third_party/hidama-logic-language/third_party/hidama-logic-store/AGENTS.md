# AGENTS.md

Shared rules for every hidama repository: https://github.com/V-Sekai-fire/hidama-fdb/blob/main/AGENTS.md

## This repository

The shared foundation layer of hidama. It holds the NetphysTxn concept every layer reads and writes through (`INetphysTxn.h`), an in-memory transaction with commit faults (`MemTxn.h`), `Sha256.h`, the FDB string-tuple codec (`StoreTuple.h`) and the keyspaces and the only code that builds their keys (`StoreRelations.h`: `edb`, `edbr`, `rule`, `asset` and a FlowRV guest's own rows).

This repository may include only its own files. It is header-only C++20 with no FoundationDB and no Flow. Other repositories vendor it under `third_party/hidama-logic-store` and link `hidama::logic_store`.

### Publishing
Until the fork cut, this repository is published from V-Sekai-fire/datasource-foundationdb by `git subtree split` of the fork's hidama layout. The split tooling is `extract.py` and `sync.py` on the desk that holds the layout branch. A change made directly in this repository must also be made in that layout before the next sync, or the sync loses it. This repository has no merge queue and no required status checks.

### The layer rule
The store includes only its own files. It is the one layer that the others may include.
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

`account-names` keeps Windows account names out of the repository:

    git grep -n -I -i -E '([a-z]:|/mnt/[a-z])[\\/]+users[\\/]+[a-z0-9_]' -- .    # must print nothing

`reuse lint` (`.github/workflows/reuse.yml`):

    pipx run --spec reuse==6.3.0 reuse lint

### Generated files
None.

### Vendored trees
None. This repository is the tree that hidama-logic-language, hidama-island and hidama-netphysd vendor. `scripts/check_vendored_trees.py` is the check they run; it lives here so every consumer vendors one copy. A change here reaches a consumer only when the consumer's PR runs `git subrepo pull third_party/hidama-logic-store`. The check reads a subrepo's `.gitrepo` pin, and an older squash commit when there is no `.gitrepo`.
