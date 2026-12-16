# hidama-netphysd

netphysd, the hidama server, and the code that composes the layers:

- `src/netphysd_main.cpp`, `include/netphys/`: the server, the game wire (`NetphysWire.h`) and the
  composition of the layers (`NetphysCore.h`).
- `tools/`: `seed`, `conflict_probe`, `netphys_loadclient`, `resident_proof`, `space_feed_proof`,
  `predict_differential`.
- `workloads/`, `guests/`: the FoundationDB simulation workloads and the guests they load. They build
  inside fdbserver, so this repository carries them but does not build them yet.
- `third_party/`: hidama-logic-store, hidama-logic-language, hidama-island, hidama-flowrv and hidama-wt,
  vendored as git subrepos that track `main`. CI checks each tree against its upstream at the commit its
  `.gitrepo` pins, and that the store copies nested in the language and island trees are the same tree.

`nix build .#netphysd` builds against the libfdb_c of the FoundationDB fork, the flake's one input. The
`netphys` workflow runs every gate that needs no live cluster.

The code comes from V-Sekai-fire/datasource-foundationdb, which keeps its history. Apache-2.0, see LICENSE.
