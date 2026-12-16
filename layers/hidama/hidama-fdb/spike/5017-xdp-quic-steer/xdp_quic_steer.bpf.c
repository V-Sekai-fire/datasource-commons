// SPDX-License-Identifier: MIT
// Copyright (c) 2026 K. S. Ernest (iFire) Lee
//
// Linux XDP adapter — the thin OS wrapper around the shared surface (quic_lb.h). It gets (data,
// data_end) from the kernel xdp_md, decodes the QUIC-LB server id, and redirects the connection to the
// owning local AF_XDP worker via XSKMAP (the one redirect target ebpf-for-windows also has). A
// Linux-only DEVMAP/XDP_TX DSR variant for cross-machine fan-out can sit behind #ifdef __linux__ later;
// it is NOT portable to Windows. Verify + load on a native-XDP NIC for the perf run.
#include <linux/bpf.h>
#include <bpf/bpf_helpers.h>

#include "quic_lb.h" // the shared surface; override QUIC_LB_* via -D to match fz_quic

// sid -> XSKMAP index (which local AF_XDP worker owns the connection). Populated by the loader.
struct {
	__uint(type, BPF_MAP_TYPE_HASH);
	__uint(max_entries, 4096);
	__type(key, __u32);
	__type(value, __u32);
} sid_to_xsk SEC(".maps");

// AF_XDP sockets, one per local QUIC worker; bound by the loader.
struct {
	__uint(type, BPF_MAP_TYPE_XSKMAP);
	__uint(max_entries, 64);
	__type(key, __u32);
	__type(value, __u32);
} xsks SEC(".maps");

SEC("xdp")
int xdp_quic_steer(struct xdp_md *ctx)
{
	void *data = (void *)(long)ctx->data;
	void *data_end = (void *)(long)ctx->data_end;

	unsigned int sid;
	if (quic_lb_decode(data, data_end, &sid) != QUIC_LB_STEER)
		return XDP_PASS;

	unsigned int *xsk = bpf_map_lookup_elem(&sid_to_xsk, &sid);
	if (!xsk)
		return XDP_PASS; // unknown server id -> let it go up the stack

	return bpf_redirect_map(&xsks, *xsk, XDP_PASS); // to the worker's AF_XDP socket; PASS on miss
}

char _license[] SEC("license") = "GPL";
