# RFD66606-5018 — fdbserver HTTP/3 data plane (authority request path + EntityPacket wire)

(The scheduled build of the [edge & transport design](../../docs/design/edge-transport.md): the
data-plane handler that the two-phase clients' Stage 3 depends on.)

The HTTP/3 transport in `fdbserver` already exists (fz_quic / `FLOWQUIC=ON` over vendored picoquic), and
the HTTP/3 → REBAC authority path is already proven **in-simulator** by fork
[`#24`](https://github.com/V-Sekai-fire/datasource-foundationdb/pull/24) (spike 5014 slice B:
`HidamaWt.actor.cpp` drives `fz_quic` in-process under Sim2 — logical-microsecond clock, sim-RNG
entropy, fixed-clock cert validation — and runs the `holds`/`controls` commit on the ambient Flow
`Transaction`). This spike **takes that same path to the real socket** and builds the application layer
on top: a post-rendezvous client connects directly to the owning `fdbserver`, which verifies its
capability and applies the authority mutations **inside the guarded commit**, over a defined EntityPacket
wire contract. It moves the old in-process relay's `rebac_apply` (`spike/5014/gateway.cpp`) into
`fdbserver`'s own QUIC request path — so the store is the referee at the wire, with no separate app tier.

## What it builds (on the existing fz_quic transport)

- [ ] **HTTP/3 request handler in `fdbserver`** — serve request/response on fz_quic, plus datagrams for
  the authoritative state-feed; the handler runs in the `fdbserver` process that owns the shard.
- [ ] **Capability check inside the guarded commit** — the scoped RFD66606-2288 macaroon (minted by the
  designated gateway, bound to the routable CID) is verified by the referee, together with the REBAC
  check (RFD66606-2200), in the strict-serializable commit. No cap, no commit.
- [ ] **`rebac_apply` in the request path** — GRAB / TAKE / RELEASE as referee-gated guarded commits
  (the authority tick proven in spike 5014, fork `#27`), driven from the HTTP/3 request instead of the
  in-sim relay.
- [ ] **EntityPacket wire contract** — frame the 100-byte packet (spike 5013 + the updated codec) over
  HTTP/3: the request op and the AOI state-feed as datagrams. **Publish this contract** — it is what the
  Babylon/Godot client transports match.
- [ ] **Ownership routing hooks** — Mode A (intra-cluster FDB-RPC forward to the owner) and Mode B
  (re-issue a routable CID via `NEW_CONNECTION_ID` so the client re-steers to the owner), per the design.
- [ ] **AOI query + 64 Hz authoritative state-feed** — the owning process serves the area-of-interest
  read and the tick feed from its shard.

## Gates / dependencies

1. **fz_quic HTTP/3 transport** — done (the hours already spent adding HTTP/3 to `fdbserver`).
2. **Routable CID + macaroon from the designated gateway** — the bootstrap (peer-owned Fly gateway);
   this spike consumes the `(CID, cap)` it mints.
3. **fork [`#24`](https://github.com/V-Sekai-fire/datasource-foundationdb/pull/24)** — the in-sim
   WebTransport/HTTP-3 → REBAC workload (slice B): the deterministic Sim2 proof of this exact path. This
   spike's in-sim bar is essentially what `#24` establishes; the new work is the real socket + the
   capability, routing, and wire contract.
4. **spike 5013** (EntityPacket + codec), **spike 5014 / fork `#27`** (netphys REBAC authority tick),
   **[edge & transport design](../../docs/design/edge-transport.md)**, RFD66606-2288 + -2200.

## Verification

- **In-sim** (Sim2-deterministic): the authority path over the HTTP/3 handler is fork-free and
  double-run bit-identical (the 5011/5014 bar).
- **Real socket** (the plan's S2 bar): a real HTTP/3 client reaches the owning `fdbserver` outside the
  simulation and gets one authoritative GRAB/TAKE/RELEASE + a state-feed, with a wrong/expired cap
  rejected.
- **Wire contract published** for the client transports (the peer's Stage 3 dependency).

## Status — scheduled, not built

Seed/plan only. The transport exists; the data-plane handler above is the work. Consumers (the
two-phase Babylon/Godot clients + the Fly designated gateway) planned no date around it, so this is the
milestone that unblocks their Stage 3.
