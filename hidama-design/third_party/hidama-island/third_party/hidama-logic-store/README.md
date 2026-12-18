# hidama-logic-store

The bottom layer of hidama. It holds the relations the logic store owns and the only code that builds
their keys:

- `include/logicstore/StoreRelations.h`: facts (`edb`, `edbr`), rules (`rule`), content-addressed blobs
  (`asset`) and a FlowRV guest's own rows (`flowrv/`), with their readers and writers.
- `include/logicstore/StoreTuple.h`: the FDB string-tuple codec those keys use.
- `include/logicstore/INetphysTxn.h`: the NetphysTxn concept every layer reads and writes through.
- `include/logicstore/MemTxn.h`: an in-memory NetphysTxn with commit faults, for tests.
- `include/logicstore/Sha256.h`.

Header-only, C++20, no FoundationDB and no Flow. Consumers vendor this repository with
`git subtree add --squash --prefix third_party/hidama-logic-store` and link `hidama::logic_store`.

The code comes from V-Sekai-fire/datasource-foundationdb, which keeps its history. Apache-2.0, see LICENSE.
