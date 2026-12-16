# bench — the benchmarks game

Competitive, reproducible, published benchmarks. Many variants of each task, head-to-head, no
cheating (full FDB guarantees preserved — no snapshot reads / GRV cache).

**Opponents:** raw FDB (`fdb_floor`), SQLite-on-FDB, PostgreSQL, CockroachDB (Oxide's FOSS fork
`oxidecomputer/cockroach`), SpiceDB (REBAC), and our own naive→optimized variants.

**Tasks:** YCSB A–F; 400K single-row commits/s on one logical database; the `game_load` player-day
(save-age); the flagship event-load trace; a REBAC check workload; a transitive-closure task.

**Rules:** plain Linux runner only; `fdb_floor` first; interleaved A/B ≥3 rounds; report
p50…p99.9999/max + hitches; FDB round-trip counts beside latency; print each arm's binary hash.

Run via the Nix-flake GitHub Actions benchmark workflow; results committed here.
