# Unlock write-throughput scaling by cores

**Status:** Open · **Tag:** `[design]` · **Contributors:** K. S. Ernest (iFire) Lee; V-Sekai

The wall of about 1,000 commits a second is the gate cluster's minimal transaction system: `configure new
triple ssd-rocksdb-v1` with no role counts recruits one commit proxy, one resolver, and one TLog on one storage
shard, so client cores cannot help.

The unlock, decided as roles plus storage shards, is FoundationDB's own horizontal scaling: more commit
proxies, resolvers, and TLogs; split the Morton keyspace across more storage shards and teams; and pin each
single-threaded `fdbserver` role to a physical core with `taskset`. On an eight-core box, pin the
commit-pipeline roles and the storage, let the singletons share, and let the clients float. The core-pinned
`web/fdb_up_scaled.sh` harness and the owner-partitioned `tide_mako` cell-guard range have landed
(`a2d0da93b3`).

Remaining work: stand it up; confirm the `("tidepool", …)` range spans multiple shards; re-run
`run_isolated_cores_sweep.sh` to show entity-updates per second rising with cores, against the flat baseline of
about 52,000; then run the tide-client player ramp against the scaled cluster for the players-held count under
the marks, which is the score.
