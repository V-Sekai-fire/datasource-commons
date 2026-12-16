# hidama-island

The island layer of hidama: the transactions that own an island's rows, over the NetphysTxn concept.

- `include/island/NetphysKeys.h`: the authority keys. `key_inventory.tsv` lists every key any hidama
  layer builds, with the layer that owns it; `scripts/check_netphys_key_inventory.py` checks it.
- `include/island/NetphysReferee.h`: the authority referee (`rebacApply`, `doGuardedCommit`).
- `include/island/NetphysLease.h`, `NetphysRoute.h`, `NetphysMerge.h`, `NetphysMorton.h`: the island lease,
  routing, merge and Morton order.
- `tools/`: the lease, ghost, route and merge differentials against the Lean model, `throw_across_proof`
  and `ghost_replay_proof`.

Header-only, C++20, no FoundationDB and no Flow. The store is vendored at
`third_party/hidama-logic-store` (git subtree, squashed). Consumers link `hidama::island`.

The code comes from V-Sekai-fire/datasource-foundationdb, which keeps its history. Apache-2.0, see LICENSE.
