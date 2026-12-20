# Nix dev loop (fast `fdbserver` iteration)

This fork builds `fdbserver` and `libfdb_c` from scratch. A full build compiles about 702
translation units (TUs) and takes about 40 min cold. The hermetic `nix build` uses `src = self`, so
any repo change (a branch, a rebase, an edit) rehashes the derivation and recompiles everything.

For day-to-day iteration, use the `nix develop` shell. The shell keeps a persistent incremental build
tree and recompiles only the TUs you touch.

## The loop

```sh
nix develop            # same toolchain + inputs as the hermetic build

# once per checkout — merge Apple's tree in, then configure into a persistent, gitignored build/ dir:
fdb-use-upstream
cmake -G Ninja -B build -S . $FDB_CMAKE_FLAGS

# after every edit — rebuilds only changed TUs (seconds, not 40 min):
ninja -C build fdbserver
ninja -C build lib/libfdb_c.so   # the client lib instead
```

`build/` persists across shells, branches, and rebases, so a rebuild touches only the changed
translation units plus the final link. Git ignores `build/` and `result*`.

## The checkout is the overlay

The repository carries the V-Sekai files and the seventeen upstream files the fork modifies.
`flake.nix` (`upstreamFdbSource`) fetches Apple's tree at the pinned release and lays it over them at
build time. A fresh clone therefore lacks `flow/`, `fdbrpc/`, `fdbclient/`, fdbserver's core
subsystems, and `tests/`, and `cmake -S .` has nothing to add until they are there.

`fdb-use-upstream` builds `.#fdb-source`, the same combined tree as a store path. It merges that tree
into the checkout with `cp -rn`, which never overwrites a file that is already there. The overlay's
copies therefore win, and the merge leaves no diff in the tracked files.

`fdb-use-upstream` lists the paths it brings in. It lists them in `.git/info/exclude`, not in the
tracked `.gitignore`, so `git status` stays clean. Those paths stay untracked. Re-run
`fdb-use-upstream` after you switch branches: the merge follows the tree, and a branch that changes an
upstream file changes what the merge lays down.

## Why the shell matches the hermetic build

`nix develop` pulls the derivation's exact inputs via `inputsFrom = [ fdb ]`: the gcc-16 stdenv,
`cmake`/`ninja`/`pkg-config`/`git`/`which`/`dotnet-sdk_9`/the jinja2 python, and
`openssl`/`lz4`/`zlib`/`jemalloc` with their `NIX_CFLAGS_COMPILE`. That last input matters. A bare
`ninja` outside the shell fails on `openssl/evp.h: No such file`, because the nix gcc-wrapper ignores
`/usr/include` and only the shell's `NIX_CFLAGS_COMPILE` carries the `-I` for the build inputs.

The configure flags come from `$FDB_CMAKE_FLAGS`, the same `fdbCmakeFlags` list the derivation
configures with (shared in `flake.nix`). It is a `Release` build with no `-ffast-math` /
`-ffp-contract=fast`, so a shell-built binary is functionally equivalent to the gate binary and
simulation determinism holds.

## Dependency sources (boost / fmt / msgpack / toml11)

The hermetic build pins these four and rewrites the cmake URLs to local store tarballs (no network in
the sandbox). The dev shell exposes the same pins as `$BOOST_TARBALL`, `$FMT_TARBALL`,
`$MSGPACK_TARBALL`, `$TOML11_TARBALL`.

- Default: the first `cmake` configure fetches them over the network, from the same URLs and the same
  versions the cmake files already hardcode.
- Offline or store-backed: run `fdb-use-local-deps` (a function the shell defines) before you
  configure. It rewrites the four cmake URLs to the `$*_TARBALL` store paths, as the derivation's
  `postPatch` does. It edits tracked cmake files. To revert, run `git checkout cmake/ CMakeLists.txt`.

## The netphysd loop

`netphysd` and the proofs under `fdbserver/netphys/tools/` are ninja targets of the same `build/`
tree, and both are `EXCLUDE_FROM_ALL`, so name them:

```sh
nix develop
cmake -G Ninja -B build -S . $FDB_CMAKE_FLAGS      # once, as above
ninja -C build netphysd                            # the sidecar
ninja -C build resident_proof silent_island_proof  # a proof
```

`fdbserver/netphys/run_local.sh` starts the sidecar against a fresh local single-node cluster and
takes its binaries from this `build/` (`BUILD=` overrides the path).

The standalone netphysd configures a different project. Another repository builds it against
`.#fdb-runtime`, and `.github/workflows/netphys-flow.yml` builds it too. It therefore has its own
shell:

```sh
nix develop .#netphys-flow
cmake -G Ninja -B build-flow -S packaging/netphys-flow \
  -DCMAKE_PREFIX_PATH="$FDB_RUNTIME_PREFIX" $NETPHYS_FLOW_OPENSSL_FLAGS
ninja -C build-flow && ./build-flow/netphys_flow_proof
```

The shell exports `$NETPHYS_INCLUDE_ROOT`, `$NETPHYS_FZ_ROOT`, and `$FDB_RUNTIME_PREFIX`. When you
start it inside the repo, it points the first two at the checkout. Both `packaging/netphys-flow` and
its `sim/` twin read those two from the environment when no `-D` flag names them, so a bare
`cmake -B build-flow -S packaging/netphys-flow` configures too.

## The other shells

| Shell | What it is for |
|---|---|
| `nix develop` | the fdbserver and libfdb_c loop above |
| `nix develop .#netphys-flow` | the standalone netphysd against `.#fdb-runtime` |
| `nix develop .#format` | `prek run --all-files`, with the clang-format 19 `format.yml` uses |
| `nix develop .#tidy` | clang-tidy 21 over the compile database `tidy.yml` builds |
| `nix develop .#morton-lean` | regenerate the committed Morton C from `layers/vsekaiCommons/morton/lean` |

## Keep the dev shell and the gate separate

The dev-shell binary is for iteration. The final BUGGIFY determinism gate (and any reproducibility
claim) always runs the hermetic `nix build .#fdbserver`: sandboxed, pinned deps, no host leakage.

| | Use | Command |
|---|---|---|
| **Dev shell** | fast iteration, incremental | `nix develop` → `ninja -C build fdbserver` |
| **Hermetic gate** | the BUGGIFY determinism gate, reproducibility | `nix build .#fdbserver` |

The two share flags, so a green dev build is a good predictor of a green gate build, but the gate is
the source of truth.
