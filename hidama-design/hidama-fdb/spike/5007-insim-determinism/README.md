# RFD66606-5007 — in-sim BUGGIFY determinism

The architecture rests on running the engine under FoundationDB's deterministic simulator
(`fdbserver -r simulation` + BUGGIFY). This spike re-validates that foundation on a **locally
built** `fdbserver`: `HidamaWorkload` (a stateless many-writer) runs **bit-deterministically per
seed** — the `Unseed` reproduces across two runs of a seed and differs across seeds.

## Apparatus

`run.sh` runs the built `fdbserver` under simulation twice per seed (BUGGIFY on) and compares the
`Unseed`. Workload source is `fdbserver/workloads/Hidama.actor.cpp` in the fork; the test spec is
`docs/sim/Hidama.toml` (`testName = 'Hidama'`, `nodeCount = 200`).

```
FDBSERVER=/path/to/build/bin/fdbserver ./run.sh
```

## Result (2026-11-29) — `IN-SIM DETERMINISM PASSED`

```
  [PASS] seed 12345 -> Unseed 82409 (reproduced across two runs)
  [PASS] seed 99999 -> Unseed 44959 (reproduced across two runs)
  [PASS] different seeds -> different interleaving (82409 vs 44959)
```

(The `Unseed` values differ from the parked proof's — 63912/79038 — because this is a freshly
built binary; the invariant that matters is per-seed reproducibility + cross-seed divergence.)

## Building the fdbserver (FDB 7.3 fork on Fedora 44 / clang 22)

The fork's own CI (`.github/workflows/fdb-portability.yml`) is macOS/Windows; this is the Linux
recipe that worked here, out-of-source in `build/`:

```
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DUSE_JEMALLOC=OFF -DSSD_ROCKSDB_EXPERIMENTAL=OFF \
  -DOPENSSL_USE_STATIC_LIBS=FALSE \
  -DBUILD_TESTING=OFF -DBUILD_DOCUMENTATION=OFF -DWITH_SWIFT=OFF \
  -DWITH_JAVA_BINDING=OFF -DWITH_GO_BINDING=OFF -DWITH_RUBY_BINDING=OFF \
  -DCMAKE_POLICY_VERSION_MINIMUM=3.5
ninja -C build fdbserver     # ~20-40 min, RocksDB off
```

Deviations from a stock build, each forced by Fedora 44's newer toolchain:
- `OPENSSL_USE_STATIC_LIBS=FALSE` — FDB forces static OpenSSL, but Fedora ships no `libcrypto.a`;
  the `.so` is present, so link dynamically.
- `lz4-static` package — `fdbserver` needs `liblz4.a`.
- `libcxx-devel` / `libcxxabi-devel` — FDB compiles with `-stdlib=libc++`.
- `SSD_ROCKSDB_EXPERIMENTAL=OFF` — skips the huge RocksDB from-source build (not needed for sim).
- One source patch: `fdbclient/include/fdbclient/BlobCipher.h` drops the stale, unused
  `#include <openssl/engine.h>` (removed in OpenSSL 3.x). The ENGINE API is used nowhere in the tree.

## Scope

Re-establishes the simulator-determinism foundation and HidamaWorkload reproducibility. The harder
in-sim property — a libriscv **guest** staying deterministic under BUGGIFY — needs the stored-proc
layer and is the follow-up to R1 (5002). Failover (R2) builds a `ZoneFailoverWorkload` on this same
binary.
