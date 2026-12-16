# AGENTS.md

Shared rules for every hidama repository: https://github.com/V-Sekai-fire/hidama-fdb/blob/main/AGENTS.md

## This repository

The WebTransport component of hidama: `fz/` (WebTransport over QUIC: `fz_ca`, `fz_quic`, the frame transport and casync) and the space feed (`include/wt/NetphysFeed.h`, `src/NetphysFeed.cpp`: one fz session per peer, sans-io). The feed carries opaque datagrams; the frames of the game wire belong to hidama-netphysd. `space_feed_proof` lives in hidama-netphysd, not here. It has no FDB data.

This repository may include only its own files. fz keeps its own include style (`fz_quic.h`). Consumers link `hidama::wt`.

### Publishing
Until the fork cut, this repository is published from V-Sekai-fire/datasource-foundationdb by `git subtree split` of the fork's hidama layout. The split tooling is `extract.py` and `sync.py` on the desk that holds the layout branch. A change made directly in this repository must also be made in that layout before the next sync, or the sync loses it. This repository has no merge queue and no required status checks.

### The layer rule
The component includes only its own files. It is a component, not a layer, because it holds no relations.
Every file has exactly one owner row in `layers.tsv`, which hidama-netphysd holds. A layer owns whole relations, and a key stays (space, relation, key columns...).

### Checks
All three workflow jobs run on pull requests to `main` and on pushes to `main`. This is what CI runs, in order.

`test`:

    cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release
    cmake --build build
    sudo apt-get install -y clang-format-19
    git ls-files -z -- '*.c' '*.h' '*.cpp' '*.hpp' ':(exclude)third_party' ':(exclude)fz' | xargs -0 -r clang-format-19 -i
    git diff --exit-code

CI only builds. The tests that run the feed are in hidama-netphysd.

`account-names` keeps Windows account names out of the repository:

    git grep -n -I -i -E '([a-z]:|/mnt/[a-z])[\\/]+users[\\/]+[a-z0-9_]' -- .    # must print nothing

`reuse lint` (`.github/workflows/reuse.yml`):

    pipx run --spec reuse==6.3.0 reuse lint

### Generated files
None.

### Vendored trees
`fz/thirdparty/mbedtls`, `fz/thirdparty/picoquic` and `fz/thirdparty/picotls` are copies of upstream libraries. Change them upstream and copy the new release in; never edit them in place. They keep their own holders and licenses (MIT, Apache-2.0 for Mbed TLS by choice, CC0-1.0 for SipHash), which `REUSE.toml` records. fz's own files carry MIT headers.
