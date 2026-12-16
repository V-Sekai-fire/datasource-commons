# Edge & transport

> Part of the [hidama design](../hidama-design.md): a strong-consistency relational-logic store on FoundationDB for OLTP
> MMORPG. How a client reaches the authoritative store, who terminates TLS, and why the path is as
> short as it is. Builds on [5005 — QUIC/HTTP-3 in Flow](5005-quic-in-flow.md),
> [5006 — transport in the simulation](5006-transport-in-sim.md),
> [5008 — zone-authority lease & failover](../../spike/5008-zone-failover/README.md), and
> [5017 — XDP QUIC-LB steering](../../spike/5017-xdp-quic-steer/README.md).

## Decisions

- **FoundationDB speaks HTTP/3.** The fork builds QUIC/HTTP-3 into `fdbserver` itself (`FLOWQUIC=ON`,
  fz_quic over vendored picoquic). So an `fdbserver` process is a QUIC endpoint — there is no separate
  app server to translate QUIC into the FDB client protocol.
- **The zone "fleet" is FoundationDB instances, not an app tier.** A zone is a key range in the
  positional / Morton keyspace, owned by whichever `fdbserver` holds that shard and runs the FlowRV
  referee for it. "Which zone" is a key, not a network destination.
- **No Caddy.** TLS/QUIC is terminated by the component that legitimately needs the plaintext — the
  Elixir web edge, or the owning `fdbserver` — and the reverse-proxy hop is gone. The two use
  **different trust roots** (see [Trust roots](#trust-roots)): the gateway a public CA, `fdbserver` a
  private one.
- **The web edge terminates HTTP/3 in pure BEAM.** Elixir does QUIC/HTTP-3 without a native NIF
  (`erlang_quic`/`quic`, which hackney 3.1 adopted in place of ~1.3M lines of C, or `nquic`, which uses
  OTP's own `ssl`/`crypto`). No msquic, no Rust — nothing to cross-compile, and a smaller crypto audit
  surface. (This is a different QUIC stack than the game edge's picoquic; the two tiers do not share it.)
- **One build system.** All platforms (Linux, Windows via llvm-mingw, macOS via osxcross) build from
  the Nix flake; there is no native per-platform CI matrix.

## The three terminators

Exactly two components terminate TLS, both because they must; a third routes without ever terminating.

| Component | Terminates TLS? | Why it is sound |
|-----------|-----------------|-----------------|
| **Designated gateway** (Elixir) | yes | it authenticates the client against OpenBao — it has to see the request; control-plane only, **public-CA** cert (browser-facing) |
| **Owning `fdbserver`** | yes | it is the data owner and the FlowRV referee; termination is end-to-end to the owner, **private-CA** cert (controlled, pinned clients) |
| **XDP steerer** | **never** | a dumb L4 Connection-ID router; holds no key, decrypts nothing |

"No TLS termination" is a property of the **router tier**, not a blanket rule. The authenticating
gateway and the data owner are legitimate terminators; the router is not.

## Trust roots

The two terminators use **different certificate authorities**, chosen by whether we control the client:

- **Designated gateway → public CA** (ACME / Let's Encrypt or a commercial CA). It faces cold and
  browser clients that validate against WebPKI, so its cert must chain to a publicly-trusted root. This
  is the one place ACME is kept.
- **Owning `fdbserver` → a separate private CA root** (OpenBao PKI), also used intra-cluster. The
  clients that reach `fdbserver` directly are **ours** — we control their build and therefore the
  HTTP/3 client behaviour and fingerprint — so we ship/pin our own root rather than trusting WebPKI.

The private data plane is strictly stronger for the authoritative path: cert-pinning (resistant to
public-CA mis-issuance), mutual TLS against our own client roots, independence from the public-CA
ecosystem, and — because our client's TLS fingerprint is known — the option to allowlist on it and
reject any connection that is not our client at the `fdbserver` edge. Public trust is used only where we
do not control the client; private, pinned trust everywhere we do.

## The path, collapsed

Before: `browser → Caddy → Elixir gateway → FDB`. After, split by edge:

```
web edge    client ──HTTP/3──▶ Elixir (terminates, Bao-auth) ──libfdb_c──▶ FDB cluster
game edge   client ──QUIC──▶ XDP steer (no termination) ──▶ owning fdbserver (terminates end-to-end,
                                                              runs the FlowRV referee, holds the shard)
```

The data plane on the game edge is `client ↔ owner` direct: the authoritative commit runs on the same
process that terminated the connection — termination, the shard, and the referee co-locate, with no
cross-process hop for the commit. This is the Record Layer pattern's "the store is the referee" made
literal at the wire.

## Owner routing — Mode A and Mode B

Because FDB relocates shards (rebalance, failover), the owner of a zone is not fixed, so a Connection-ID
cannot statically name it. The `fdbserver` that a connection lands on resolves this itself; the steerer
stays dumb. An ownership check is a local Morton key-range test against the process's own shard
assignment — a comparison, not a lookup.

- **Mode A — route to the owner (server-side forward).** A non-owner forwards the operation to the
  owner over FDB's existing intra-cluster RPC. Transparent to the client; one hop, inside the
  Bao-PKI-mTLS cluster boundary. Nearly free — it is how FDB already works — and the zero-config default.
- **Mode B — tell the other side (owner redirect).** A non-owner hands the client a new **routable
  Connection-ID** encoding the real owner (QUIC-LB `NEW_CONNECTION_ID` / config rotation). The client's
  subsequent packets XDP-route straight to the owner. After one redirect, termination happens **only at
  the true owner**. Self-healing: when a shard moves, the old owner (now a non-owner) re-issues a fresh
  CID to the new owner.

**Chosen: Mode B, with Mode A as the free fallback.** Mode B is both fewer-hops and the tightest
confidentiality posture once warm; Mode A rides FDB's own routing when a redirect has not yet happened.

## Designated gateways — the CID bootstrap

A cold client's first Initial packet carries a client-chosen random Connection-ID with no server-id, so
it cannot yet be routed to an owner. The **designated gateways** resolve this: a cold client reaches a
gateway (QUIC terminated there, authenticated against OpenBao), and the gateway returns the owner's
**routable Connection-ID**. Every warm zone connection thereafter routes directly to the owner.

So the gateway is a **per-session rendezvous, not a per-request proxy** — it is hit once to get routed,
never on the data path. The gateways are stateless (state is in FDB), so any gateway bootstraps any
client and a plain L4 load balancer (or DNS) across the gateway fleet suffices; they need no QUIC-LB
affinity of their own. Cold contact therefore terminates at a component that is *meant* to see the
request (the authenticator), never at an arbitrary data node.

## The routable CID is a capability

Deciding "you may reach owner N for zone Z" is an authorization decision, so the gateway mints the
routable Connection-ID **together with a scoped macaroon** (the guest-capability model, RFD66606-2288),
minted from a REBAC check (RFD66606-2200). Possession of `(CID + capability)` is what authorizes
reaching the owner; the owner verifies the capability **inside its guarded commit**. The CID bootstrap
is thus not a separate mechanism — the gateway is a capability issuer whose tokens are also
network-routable.

## SOC 2 (Confidentiality)

- The public router (XDP) holds no key and never decrypts; the only thing it reads is the routing tag
  in the Connection-ID, and QUIC-LB's encrypted-CID method can obscure even that.
- Key custody is confined to the authenticating gateway (public-CA cert) and the data owners
  (private Bao-PKI root, pinned by our controlled clients) — see [Trust roots](#trust-roots).
- Game/authority traffic is encrypted end-to-end to its owner (Mode B); Mode A's forward is intra-cluster,
  inside the mTLS boundary.

## Decided vs. to build

Decided: the terminator model; no Caddy; Elixir pure-BEAM HTTP/3; Mode B + designated-gateway bootstrap;
CID-as-capability; one Nix build. The `fdbserver` HTTP/3 data-plane handler is **scheduled as
[spike 5018](../../spike/5018-fdbserver-quic-dataplane/README.md)** (the transport already exists; the
handler is the work). Within it, to build / verify: the Elixir QUIC library choice (`erlang_quic`
OTP 26+ vs `nquic` OTP 27+) and its licence/API stability; the picoquic QUIC-LB encoding (clear method
first, per 5017); the `NEW_CONNECTION_ID` re-issue on shard moves; the gateway's CID+macaroon minting.

> Reconciliation with [5017](../../spike/5017-xdp-quic-steer/README.md): 5017 was scoped to steer a
> "game/zone-server fleet." There is no app fleet — the steerer's targets are the HTTP/3-speaking
> `fdbserver` instances, and the CID server-id names the entry/owner process, resolved by Mode A/B
> above. The `quic_lb.h` decode is unchanged; only what it points at is clarified.
