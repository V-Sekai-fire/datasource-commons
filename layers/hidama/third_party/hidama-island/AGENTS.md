# AGENTS.md

Shared rules for every hidama repository: https://github.com/V-Sekai-fire/hidama-fdb/blob/main/AGENTS.md

## This repository

The island layer of hidama: the transactions that own an island's rows, over the NetphysTxn concept. It holds the authority keys (`NetphysKeys.h`), the lease, route, merge and Morton order, the referee (`NetphysReferee.h`: `rebacApply`, `doGuardedCommit`), the differentials and proofs in `tools/`, and the key inventory (`key_inventory.tsv`, with `key_inventory.md` as its guide).

This repository may include only its own files and hidama-logic-store. It is header-only C++20 with no FoundationDB and no Flow. Consumers link `hidama::island`.

### Publishing
Until the fork cut, this repository is published from V-Sekai-fire/datasource-foundationdb by `git subtree split` of the fork's hidama layout. The split tooling is `extract.py` and `sync.py` on the desk that holds the layout branch. A change made directly in this repository must also be made in that layout before the next sync, or the sync loses it. This repository has no merge queue and no required status checks.

### The layer rule
The island includes only its own files and hidama-logic-store.
Every file has exactly one owner row in `layers.tsv`, which hidama-netphysd holds. A layer owns whole relations, and a key stays (space, relation, key columns...).

### Checks
All three workflow jobs run on pull requests to `main` and on pushes to `main`. This is what CI runs, in order.

`test`:

    python3 third_party/hidama-logic-store/scripts/check_vendored_trees.py --upstream-base https://github.com/V-Sekai-fire
    python3 scripts/check_netphys_key_inventory.py --self-test
    python3 scripts/check_netphys_key_inventory.py --owner island --owner store
    cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release
    cmake --build build
    ctest --test-dir build --output-on-failure
    sudo apt-get install -y clang-format-19
    git ls-files -z -- '*.c' '*.h' '*.cpp' '*.hpp' ':(exclude)third_party' | xargs -0 -r clang-format-19 -i
    git diff --exit-code

`ctest` runs the lease, merge and route differentials against the Lean model and the `throw_across` and replay proofs from `tools/`. A key that any layer builds needs a row in `key_inventory.tsv` with its owner.

`account-names` keeps Windows account names out of the repository:

    git grep -n -I -i -E '([a-z]:|/mnt/[a-z])[\\/]+users[\\/]+[a-z0-9_]' -- .    # must print nothing

`reuse lint` (`.github/workflows/reuse.yml`):

    pipx run --spec reuse==6.3.0 reuse lint

### Generated files
None. `key_inventory.tsv` is edited by hand and checked by `scripts/check_netphys_key_inventory.py`.

### Vendored trees
`third_party/hidama-logic-store` comes from `git subtree add --squash`. Change it in the hidama-logic-store repository, never in place. Update it with `git subtree merge --squash --prefix third_party/hidama-logic-store <commit>`. CI fails when the tree is not the store at the commit its squash commit names.
