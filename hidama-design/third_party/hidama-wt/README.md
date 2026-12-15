# hidama-wt

hidama's WebTransport component:

- `fz/`: WebTransport over QUIC (fz_ca, fz_quic), with mbedTLS and picoquic vendored under
  `fz/thirdparty/` with their own licenses. fz keeps its own include style (`fz_quic.h`).
- `include/wt/NetphysFeed.h`, `src/NetphysFeed.cpp`: the space feed, one fz session per peer, sans-io.
  It carries opaque datagrams; the game wire's frames belong to the server.

No FoundationDB. Consumers link `hidama::wt`.

The code comes from V-Sekai-fire/datasource-foundationdb, which keeps its history. Apache-2.0, see LICENSE; the vendored
libraries keep their own licenses.
