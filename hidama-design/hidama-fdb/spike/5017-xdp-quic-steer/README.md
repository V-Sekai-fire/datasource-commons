# RFD66606-5017 — XDP QUIC L4 Connection-ID steerer (QUIC-LB)

(Plan spike "S4": the eBPF/XDP connection-steering track for the game/zone-server QUIC fleet.)

Steer inbound QUIC (UDP) packets to the backend that owns the connection, by decoding a **server id**
from the Destination Connection ID per [draft-ietf-quic-load-balancers]. Pure L4 — no TLS, no
decryption — so it's migration-stable (routes by CID, not 4-tuple) and legal in eBPF (QUIC's TLS 1.3
can't be terminated in-kernel). **Scope: the game/zone-server QUIC fleet only** — the web edge keeps
Caddy terminating HTTP/3 in userspace.

## Minimal surface between the two implementations
The Linux and Windows steerers share **one file** and almost nothing else:

| Layer | Shared? | Where |
|---|---|---|
| Parse (eth/IP/UDP/QUIC → DCID) + QUIC-LB server-id **decode** | **100% shared** — pure byte math on `(data, data_end)`, no OS/netinet/BPF headers | `quic_lb.h` |
| Get `data`/`data_end` from the XDP context | per-OS, 1 line (Linux `(void*)(long)ctx->data`; Windows `ctx->data`) | each adapter |
| Maps `sid_to_xsk` (HASH) + `xsks` (XSKMAP) | same decl — both OSes support HASH + XSKMAP | each adapter |
| Redirect | **XSKMAP → local AF_XDP worker** — the only redirect target both support | each adapter |
| Headers, `SEC()` name, license, build/load/attach | per-OS | adapters + build |

**The contract every adapter satisfies is three lines:**
`sid = quic_lb_decode(data, data_end)` → `xsk = lookup(sid_to_xsk, sid)` → `bpf_redirect_map(&xsks, xsk, XDP_PASS)`.

So the surface = **`quic_lb.h` (the pure decode) + that 3-step contract**; each OS adapter is ~15 lines of
glue. **Deliberately outside the shared surface** (Linux-only, `#ifdef __linux__` if ever needed):
cross-machine DSR (DEVMAP/XDP_TX), `bpf_redirect`(ifindex), `sk_reuseport`. **Per-OS only:** headers, the
section-name convention (`xdp` vs `xdp/...`), and build/load (NixOS `clang -target bpf` → `.o`; Windows
`clang -target bpf` → `Convert-BpfToNative.ps1` → `.sys` + test-signing).

Files: `quic_lb.h` (shared), `xdp_quic_steer.bpf.c` (Linux adapter), `xdp_quic_steer_win.c` (Windows skeleton).

## Status — seed
- [x] `xdp_quic_steer.bpf.c` — the XDP program: parse eth/IP(v4+v6)/UDP, filter the QUIC port, extract
  the DCID (long + short header), decode the server id, `bpf_redirect_map` to the owning backend,
  `XDP_PASS` unknown; a `stats` map for the measurement.
- [ ] loader (libbpf or bpftool) — populate `backends` (server-id → ifindex) from the fleet server
  table + attach to the iface.
- [ ] NixOS flake — build the `.bpf.o` (`clang -target bpf`) + the loader, and a systemd service that
  attaches it (native XDP where available, generic fallback).
- [ ] veth test harness — synthetic QUIC packets with known DCIDs; assert steering + stats.

## Two gates (coordinated)
1. **fz_quic routable CIDs** (peer-owned): fz_quic must mint QUIC-LB CIDs that encode the backend id in
   the DCID. The decode constants in `xdp_quic_steer.bpf.c` — `CID_LEN` / `SID_OFF` / `SID_LEN` — must
   match fz's chosen layout. Plaintext-CID first; the encrypted-CID variant (AES over the CID) later.
2. **Native-XDP host** (fleet): the perf claim (lower CPU/latency than a userspace reuseport LB — the
   DirectQUIC bar) needs a bare-metal / native-XDP NIC. Fly's Firecracker is XDP-generic (SKB-mode)
   only, so on Fly this is informational, and the measurement runs on a bare-metal/local NixOS host.

## Test plan
- **Functional** (anywhere, XDP-generic ok): veth pair, inject QUIC long+short-header packets with DCIDs
  encoding server ids 0..N, assert each lands on the mapped backend and `stats[steered]` increments;
  unknown ids `XDP_PASS` and bump `stats[unknown]`.
- **Perf** (native-XDP host): drive real fz_quic connections across a client-IP migration, confirm the
  connection stays pinned to its backend via the CID, and compare CPU/latency against a userspace
  reuseport/`SO_REUSEPORT`+eBPF-sk_reuseport LB.

## Cross-platform (ebpf-for-windows) — the requirement constrains the design
Must also run on Microsoft's **ebpf-for-windows** (+ xdp-for-windows). Verified from their docs, this
forces the mechanism and rules out alternatives:
- **XDP is the only common program type.** ebpf-for-windows has XDP (+ bind / sock_addr / sock_ops) but
  **no `sk_reuseport`, no sockmap, no cgroup/skb** → the Linux-only `sk_reuseport` single-host option is
  **out**; XDP is the one cross-platform mechanism.
- **Redirect is the divergent part.** Windows XDP redirects **only to a local AF_XDP socket via
  `XSKMAP`** — **no DEVMAP/CPUMAP, no `bpf_redirect`(ifindex), no cross-machine/remote redirect**. Linux
  has devmap/XDP_TX/DSR. → the **portable** target is **XSKMAP (AF_XDP) → a local userspace QUIC
  worker** (single-host steer). **Cross-machine DSR fan-out is a Linux-only extension**, not portable.
- **Source-portable, not binary.** XDP is explicitly "not source-compatible" across the two (headers /
  APIs / context differ) → **shared parse+decode C behind `#ifdef`**, **per-OS redirect + build**: Linux
  `clang -target bpf` → `.o` (NixOS); Windows `clang -target bpf` → `Convert-BpfToNative.ps1` → `.sys`
  (+ test-signing until MS-signed), sections `SEC("xdp/...")`.
- **Perf, both OSes:** native vs generic — Linux driver-XDP; Windows xdp-for-windows `XdpEbpfMode` native
  (needs NIC driver support) vs generic. Same story as above: generic = functional, native = the perf path.
- **Design change to the seed:** switch the steerer's redirect from **DEVMAP → XSKMAP (AF_XDP)** as the
  portable core (deliver to a local QUIC worker); keep a Linux-only DSR variant behind `#ifdef __linux__`
  only if cross-machine fan-out is needed there. **Not Windows-capable at all:** cross-machine DSR,
  devmap, sk_reuseport.

## Ownership / coordination
- **fz_quic CID path = [7c0f3f]** (the fz engine / fz→fabric swap). The routable QUIC-LB CID is a
  **single shared fz_quic requirement**: the peer's new real-socket WebTransport gateway (slice-B, VR
  clients) emits the DCIDs, this XDP steerer parses them. Design the plaintext-CID encoding with [7c0f3f].
- **Native-XDP host** is a separate user question — the Windows desk (RTX 4090) is the PCVR host, **not**
  a zone-fleet NIC.
- **Placement:** a new hidama `50NN` spike serial fits the pattern.

[draft-ietf-quic-load-balancers]: https://datatracker.ietf.org/doc/html/draft-ietf-quic-load-balancers
