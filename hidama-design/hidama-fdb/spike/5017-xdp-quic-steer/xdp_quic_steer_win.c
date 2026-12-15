// SPDX-License-Identifier: MIT
// Copyright (c) 2026 K. S. Ernest (iFire) Lee
//
// Windows (ebpf-for-windows + xdp-for-windows) XDP adapter — SKELETON. Same shared surface (quic_lb.h).
// Windows XDP redirects ONLY into an XSKMAP (local AF_XDP socket) — no devmap, no cross-machine/remote.
// Build: clang -target bpf, then Convert-BpfToNative.ps1 -> .sys (+ test-signing until MS-signed).
// The section name must start with "xdp". TODO (on a Windows box): confirm the ebpf-for-windows header
// names, the xdp_md_t field names, the libbpf-style map decl, and the XSKMAP redirect key semantics
// (documented as typically rx_queue_index). The shared decode compiles as-is; only this OS glue is
// unverified until it runs under the PREVAIL verifier on Windows.
#include "bpf_helpers.h"   // ebpf-for-windows flavor (NOT Linux's <bpf/bpf_helpers.h>)
#include "ebpf_nethooks.h" // xdp_md_t and XDP_PASS/DROP/TX/REDIRECT

#include "quic_lb.h"       // identical shared surface

struct {
	__uint(type, BPF_MAP_TYPE_HASH);
	__uint(max_entries, 4096);
	__type(key, __u32);
	__type(value, __u32);
} sid_to_xsk SEC(".maps");

struct {
	__uint(type, BPF_MAP_TYPE_XSKMAP);
	__uint(max_entries, 64);
	__type(key, __u32);
	__type(value, __u32);
} xsks SEC(".maps");

SEC("xdp/quic_steer")
int quic_steer(xdp_md_t *ctx)
{
	unsigned int sid;
	// On Windows xdp_md_t, data/data_end are plain fields (no (void*)(long) cast needed).
	if (quic_lb_decode(ctx->data, ctx->data_end, &sid) != QUIC_LB_STEER)
		return XDP_PASS;

	unsigned int *xsk = bpf_map_lookup_elem(&sid_to_xsk, &sid);
	if (!xsk)
		return XDP_PASS;

	// XSKMAP redirect — the loader maps the worker to the key ebpf-for-windows expects.
	return bpf_redirect_map(&xsks, *xsk, XDP_PASS);
}
