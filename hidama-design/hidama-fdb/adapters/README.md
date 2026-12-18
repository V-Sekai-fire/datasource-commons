# adapters — concrete implementations

The outer ring. Each adapter implements a port (see [`../ports/`](../ports/)) in terms of a
real technology, and depends on the domain, never the other way round. Driving adapters call
in across a primary port; driven adapters are called out across a secondary port.

| Path | Kind | Port | What it is |
| --- | --- | --- | --- |
| [`lean/`](lean/) | driven + driving | `storage`, C ABI | The Lean implementation package. `Adapter/Fdb/` is the `storage` adapter: `@[extern]` bindings over the FDB shim (`adapters/c/fdb_shim`) implementing the `Storage` port, plus the Lean side of the stable C ABI (`CAbi`, `@[export]` → `libhidama`). A `Core/` and in-memory `Adapter/Mem/` are planned (the latter honours the same `Storage` contract for cluster-free tests). |
| [`c/`](c/) | driven + driving | `storage`, C ABI | The native seam: `fdb_shim.{c,h}` is the blocking C wrapper over `libfdb_c` (the `storage` adapter's floor); `hidama.{c,h}` is the stable embeddable C ABI (`libhidama`) — the driving adapter other languages link. `m1_smoke.*` is its gate. |
| [`driver/`](driver/) | driving | query/commit/check | The Elixir `Ecto.Adapter`, the integration surface. Consumed as a sparse dependency: `{:hidama, github: "V-Sekai-fire/hidama-fdb", sparse: "adapters/driver"}`. |

Other adapters named in the design but not yet code in this tree — the HTTP/3 (QUIC) RPC
server (driving + the `transport` driven port), the FlowRV guest ABI (driving), the
OpenBao principal/identity source (driven), and the cube-sandbox client (driving) — are
mapped onto the hexagon in
[`../docs/design/hexagonal-architecture.md`](../docs/design/hexagonal-architecture.md),
with the `spike/` experiments that back each one.
