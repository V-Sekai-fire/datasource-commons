// SPDX-License-Identifier: MIT
// Copyright (c) 2026 K. S. Ernest (iFire) Lee
//
// The MINIMAL SHARED SURFACE between the Linux and Windows (ebpf-for-windows) QUIC-LB steerers.
// Pure byte math on (data, data_end): parse Ethernet/IPv4+IPv6/UDP/QUIC, extract the Destination
// Connection ID, decode the QUIC-LB server id. NO OS/netinet headers, NO BPF maps or helpers, NO
// context type — so both XDP adapters #include this verbatim. All bounds-checked for the verifier.
//
// CID layout = picoquic's QUIC-LB (fz_quic vendors picoquic; see contrib/fz/thirdparty/picoquic/
// picoquic/picoquic_lb.{h,c}, `picoquic_load_balancer_config_t`). In the **clear/plaintext** method,
// CID byte 0 is config+rotation and the server id follows at offset 1 for `server_id_length` bytes,
// within `connection_id_length` total — so the knobs below map to SID_OFF=1, SID_LEN=server_id_length,
// CID_LEN=connection_id_length. **Requires the CLEAR method:** the stream/block-cipher modes encrypt the
// CID, which XDP cannot decode (no key, no crypto in eBPF). fz_quic vendors picoquic's QUIC-LB but does
// not yet call `picoquic_lb_compat_cid_config`; enabling routable CIDs is that config call in fz_quic's
// setup (gateway owner's change), NOT bespoke CID code. Override the knobs via -D to match that config.
#ifndef QUIC_LB_H
#define QUIC_LB_H

#ifndef __always_inline
#define __always_inline inline __attribute__((always_inline))
#endif

#ifndef QUIC_LB_PORT
#define QUIC_LB_PORT    443   // UDP destination port the fleet listens on
#endif
#ifndef QUIC_LB_CID_LEN
#define QUIC_LB_CID_LEN 8     // fz_quic's fixed server-chosen DCID length (short-header: implicit)
#endif
#ifndef QUIC_LB_SID_OFF
#define QUIC_LB_SID_OFF 1     // server-id offset within the DCID (byte 0 = QUIC-LB config byte)
#endif
#ifndef QUIC_LB_SID_LEN
#define QUIC_LB_SID_LEN 2     // server-id length in bytes (must be <= 4)
#endif

enum { QUIC_LB_PASS = 0, QUIC_LB_STEER = 1 };

// Returns QUIC_LB_STEER with *sid set to the decoded server id, else QUIC_LB_PASS. Pure; the caller
// supplies the two packet pointers from its OS xdp context and performs the OS-specific redirect.
static __always_inline int
quic_lb_decode(const void *data, const void *data_end, unsigned int *sid)
{
	const unsigned char *p = (const unsigned char *)data;
	const unsigned char *end = (const unsigned char *)data_end;

	// Ethernet II (no VLAN tag — TODO 802.1Q): [6 dst][6 src][2 ethertype]
	if (p + 14 > end) return QUIC_LB_PASS;
	unsigned short eth = (unsigned short)((p[12] << 8) | p[13]);

	unsigned int l4;          // byte offset of the UDP header
	unsigned char l4proto;
	if (eth == 0x0800) {                                  // IPv4
		if (p + 14 + 20 > end) return QUIC_LB_PASS;
		unsigned char ihl = (unsigned char)((p[14] & 0x0f) * 4);
		if (ihl < 20) return QUIC_LB_PASS;
		l4proto = p[14 + 9];
		l4 = 14u + ihl;
	} else if (eth == 0x86dd) {                           // IPv6 (no extension headers — TODO chain)
		if (p + 14 + 40 > end) return QUIC_LB_PASS;
		l4proto = p[14 + 6];
		l4 = 14u + 40u;
	} else {
		return QUIC_LB_PASS;
	}
	if (l4proto != 17) return QUIC_LB_PASS;               // IPPROTO_UDP

	// UDP: [2 sport][2 dport][2 len][2 csum]
	if (p + l4 + 8 > end) return QUIC_LB_PASS;
	unsigned short dport = (unsigned short)((p[l4 + 2] << 8) | p[l4 + 3]);
	if (dport != QUIC_LB_PORT) return QUIC_LB_PASS;

	unsigned int q = l4 + 8;                              // QUIC header offset
	if (p + q + 1 > end) return QUIC_LB_PASS;
	unsigned int cid;                                     // DCID offset
	if (p[q] & 0x80) {                                    // long header: [1][4 ver][1 dcidlen][dcid..]
		if (p + q + 6 > end) return QUIC_LB_PASS;
		unsigned char dcid_len = p[q + 5];
		if (dcid_len < QUIC_LB_SID_OFF + QUIC_LB_SID_LEN) return QUIC_LB_PASS;
		cid = q + 6;
	} else {                                              // short header: [1][dcid..] (implicit length)
		cid = q + 1;
	}
	if (p + cid + QUIC_LB_SID_OFF + QUIC_LB_SID_LEN > end) return QUIC_LB_PASS;

	unsigned int s = 0;
#pragma unroll
	for (int i = 0; i < QUIC_LB_SID_LEN; i++)
		s = (s << 8) | p[cid + QUIC_LB_SID_OFF + i];
	*sid = s;
	return QUIC_LB_STEER;
}

#endif // QUIC_LB_H
