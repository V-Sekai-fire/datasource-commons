// SPDX-License-Identifier: MIT
// Spike 5014 slice B (gateway half) — a stateless WebTransport-over-HTTP/3 gateway in front of
// hidama. A client opens a QUIC+mTLS connection (fz_quic, picoquic+picotls on mbedTLS), starts a
// WebTransport session, and sends authority requests as WT *datagrams*; the gateway runs each as the
// REBAC authority commit from spec/Hidama/Authority.lean against FoundationDB via libfdb_c, and
// replies with the outcome. The QUIC/H3/WT stack is real (RFD 5005 terminates H3 at a stateless C
// gateway; RFD 2023 carries game state on WT datagrams). Here the UDP relay between the two peers is
// in-process (deterministic, no socket flakiness) — a real socket is OS plumbing, not protocol
// fidelity. Keys match netphys_gen.py exactly: tag byte + big-endian zone + big-endian gid, with
// tag 9 = holds, 4 = owner (= controls), 5 = clock.
#define FDB_API_VERSION 730
#include <foundationdb/fdb_c.h>
#include "fz_ca.h"
#include "fz_quic.h"
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <pthread.h>

// ── request/reply framing over the WT datagram (a spike framing; the full 100-byte EntityPacket
//    field map is the slice-B packet reconciliation). Request 13 bytes, padded into a <=100 datagram.
enum { GRAB = 0, TAKE = 1, STATE = 2, RELEASE = 3 };
enum { OUT_COMMITTED = 0, OUT_DENIED = 1, OUT_CONFLICT = 2, OUT_ERR = 3 };
static const char *OUT_NAME[] = { "committed", "denied", "conflict", "error" };

static void put_be32(uint8_t *p, uint32_t v) { p[0]=v>>24; p[1]=v>>16; p[2]=v>>8; p[3]=v; }
static uint32_t be32(const uint8_t *p) { return (uint32_t(p[0])<<24)|(uint32_t(p[1])<<16)|(uint32_t(p[2])<<8)|p[3]; }
static void put_be64(uint8_t *p, uint64_t v) { for (int i=0;i<8;++i) p[i]=uint8_t(v>>(56-8*i)); }
static uint64_t be64(const uint8_t *p) { uint64_t v=0; for (int i=0;i<8;++i) v=(v<<8)|p[i]; return v; }

static int keybuf(uint8_t *out, uint8_t tag, uint32_t zone, uint32_t gid) {
	out[0]=tag; put_be32(out+1, zone); put_be32(out+5, gid); return 9;
}

// ── FoundationDB C client ───────────────────────────────────────────────────────────────────────
static FDBDatabase *g_db = nullptr;
static pthread_t g_net_thread;
static void *net_run(void *) { fdb_run_network(); return nullptr; }

// Read a key; sets *present and (for >=4/>=8 byte values) *val. Returns false only on a hard error.
static bool get_u(FDBTransaction *tr, const uint8_t *key, int klen, int width, uint64_t *val, bool *present) {
	FDBFuture *f = fdb_transaction_get(tr, key, klen, 0 /*snapshot=0 → read-conflict range*/);
	if (fdb_future_block_until_ready(f) || fdb_future_get_error(f)) { fdb_future_destroy(f); return false; }
	fdb_bool_t p = 0; const uint8_t *v = nullptr; int vl = 0;
	fdb_future_get_value(f, &p, &v, &vl);
	*present = p; *val = 0;
	if (p && vl >= width) *val = (width == 8) ? be64(v) : be32(v);
	fdb_future_destroy(f);
	return true;
}

// The REBAC authority commit (the live analogue of Authority.lean). 0 committed / 1 denied / 2 conflict / 3 error.
static int rebac_apply(uint32_t zone, uint32_t gid, uint32_t player, int action) {
	FDBTransaction *tr = nullptr;
	if (fdb_database_create_transaction(g_db, &tr)) return OUT_ERR;
	uint8_t hk[9], ok[9], ck[9], tk[9];
	keybuf(hk, 9, zone, gid); keybuf(ok, 4, zone, gid); keybuf(ck, 5, zone, gid); keybuf(tk, 2, zone, gid);
	uint64_t holder=0, owner=0, clk=0; bool hp=false, op=false, cp=false;
	if (!get_u(tr, hk, 9, 4, &holder, &hp) || !get_u(tr, ok, 9, 4, &owner, &op) || !get_u(tr, ck, 9, 8, &clk, &cp)) {
		fdb_transaction_destroy(tr); return OUT_ERR;
	}
	bool blocked = hp && uint32_t(holder) != player;        // blockedBy: held by another
	uint8_t v4[4], v8[8];
	if (action == GRAB || action == TAKE) {
		if (blocked) { fdb_transaction_destroy(tr); return OUT_DENIED; }
		if (action == GRAB) { put_be32(v4, player); fdb_transaction_set(tr, hk, 9, v4, 4); }
		put_be32(v4, player); fdb_transaction_set(tr, ok, 9, v4, 4);   // a grab takes controls too
	} else if (action == STATE) {
		uint32_t ctrl = op ? uint32_t(owner) : 0;             // un-owned → SERVER(0)
		if (ctrl != player) { fdb_transaction_destroy(tr); return OUT_DENIED; }
		uint8_t pose[12]; memset(pose, 0, sizeof pose); put_be32(pose, player);  // stand-in transform
		fdb_transaction_set(tr, tk, 9, pose, sizeof pose);
	} else { // RELEASE
		if (!(hp && uint32_t(holder) == player)) { fdb_transaction_destroy(tr); return OUT_DENIED; }
		fdb_transaction_clear(tr, hk, 9);
	}
	put_be64(v8, clk + 1); fdb_transaction_set(tr, ck, 9, v8, 8);      // advance the clock
	FDBFuture *cf = fdb_transaction_commit(tr);
	fdb_future_block_until_ready(cf);
	fdb_error_t e = fdb_future_get_error(cf);
	fdb_future_destroy(cf); fdb_transaction_destroy(tr);
	return e == 0 ? OUT_COMMITTED : (e == 1020 ? OUT_CONFLICT : OUT_ERR);
}

// ── certs from the fz session CA ──────────────────────────────────────────────────────────────────
struct Peer { char cert[4096]; char key[4096]; };
static bool mint(fz_ca *ca, const char *name, int64_t now_s, Peer *out, char *root, size_t rootcap) {
	fz_ca_root_pem(ca, root, rootcap);
	fz_key *k = fz_key_new();
	char csr[4096];
	if (!k || fz_key_csr_pem(k, name, csr, sizeof csr) < 0) return false;
	if (fz_key_pem(k, out->key, sizeof out->key) < 0) return false;
	if (fz_ca_issue(ca, csr, name, now_s - 60, FZ_MAX_SECONDS, out->cert, sizeof out->cert) < 0) return false;
	fz_key_free(k);
	return true;
}

// ── the two-peer pump (the shim.cpp pattern): deliver each side's output to the other ─────────────
static const uint32_t IP = 0x7f000001;
static void pump(fz_quic *a, uint16_t a_port, fz_quic *b, uint16_t b_port, uint64_t *t) {
	uint8_t dg[1600]; size_t count = 0; uint32_t to_ip; uint16_t to_port;
	for (int k = 0; k < 20; ++k) {
		fz_quic_prepare(a, *t, dg, sizeof dg, &count, &to_ip, &to_port);   // return ignored, as in shim
		if (count == 0) break;
		fz_quic_incoming(b, dg, count, IP, a_port, IP, b_port, *t + 5000);
	}
	*t += 5000;
}

int main() {
	// FDB client up.
	if (fdb_select_api_version(730)) { fprintf(stderr, "api_version\n"); return 1; }
	if (fdb_setup_network()) { fprintf(stderr, "setup_network\n"); return 1; }
	pthread_create(&g_net_thread, nullptr, net_run, nullptr);
	const char *cf = getenv("FDB_CLUSTER_FILE");
	if (fdb_create_database(cf, &g_db)) { fprintf(stderr, "create_database(%s)\n", cf ? cf : "(null)"); return 1; }

	// crypto + CA + both peers' certs.
	unsigned char probe[32];
	if (fz_entropy_probe(probe) <= 0 || fz_crypto_init() != 0) { fprintf(stderr, "crypto\n"); return 1; }
	int64_t now_s = (int64_t)time(nullptr);   // mbedTLS x509 verify uses the real wall clock, so bracket it
	fz_ca *ca = fz_ca_new(now_s - 3600, 86400);
	Peer sp, cp; char root[4096];
	if (!ca || !mint(ca, "server.zone.fabric.internal", now_s, &sp, root, sizeof root)
	        || !mint(ca, "client.zone.fabric.internal", now_s, &cp, root, sizeof root)) {
		fprintf(stderr, "certs\n"); return 1;
	}

	uint64_t t = 1000000;
	fz_quic *server = fz_quic_new(1, sp.cert, sp.key, root, t);
	fz_quic *client = fz_quic_new(0, cp.cert, cp.key, root, t);
	if (!server || !client) { fprintf(stderr, "quic_new\n"); return 1; }
	fz_quic_connect(client, IP, 4433, "server.zone.fabric.internal", t);
	for (int round = 0; round < 200; ++round) {
		t += 1000; pump(client, 50000, server, 4433, &t); pump(server, 4433, client, 50000, &t);
		int c = fz_quic_state(client), s = fz_quic_state(server);
		if ((c == FZ_QUIC_READY && s == FZ_QUIC_READY) || c == FZ_QUIC_CLOSED || s == FZ_QUIC_CLOSED) break;
	}
	// let the WebTransport session come up
	for (int round = 0; round < 100 && !(fz_quic_session(client) == FZ_WT_UP && fz_quic_session(server) == FZ_WT_UP); ++round) {
		t += 1000; pump(client, 50000, server, 4433, &t); pump(server, 4433, client, 50000, &t);
	}
	if (fz_quic_session(client) != FZ_WT_UP || fz_quic_session(server) != FZ_WT_UP) {
		fprintf(stderr, "WT session did not come up (client=%d server=%d)\n", fz_quic_session(client), fz_quic_session(server));
		return 1;
	}
	printf("WebTransport/HTTP-3 session up (QUIC+mTLS, picoquic/mbedTLS). Driving REBAC authority over WT datagrams:\n");

	// One request → one reply over the WT datagram path; the server runs the REBAC commit.
	auto rpc = [&](int action, uint32_t zone, uint32_t gid, uint32_t player) -> int {
		uint8_t req[100]; memset(req, 0, sizeof req);
		req[0] = uint8_t(action); put_be32(req + 1, zone); put_be32(req + 5, gid); put_be32(req + 9, player);
		fz_quic_send_datagram(client, req, sizeof req);
		for (int round = 0; round < 200; ++round) {
			t += 1000; pump(client, 50000, server, 4433, &t);
			uint8_t got[1600]; size_t n = fz_quic_take_datagram(server, got, sizeof got);
			if (n >= 13) {
				int outcome = rebac_apply(be32(got + 1), be32(got + 5), be32(got + 9), got[0]);
				uint8_t rep[8]; rep[0] = uint8_t(outcome); put_be32(rep + 1, be32(got + 5));
				fz_quic_send_datagram(server, rep, sizeof rep);
			}
			pump(server, 4433, client, 50000, &t);
			uint8_t rep[1600]; size_t m = fz_quic_take_datagram(client, rep, sizeof rep);
			if (m >= 1) return rep[0];
		}
		return OUT_ERR;
	};

	struct { int action; uint32_t gid, player; const char *label; } steps[] = {
		{ GRAB,    7, 101, "P101 grabs cube 7" },
		{ GRAB,    7, 202, "P202 grabs cube 7 (held by P101)" },
		{ STATE,   7, 101, "P101 commits cube 7 state (controls)" },
		{ STATE,   7, 202, "P202 commits cube 7 state (not controller)" },
		{ RELEASE, 7, 202, "P202 releases cube 7 (not holder)" },
		{ RELEASE, 7, 101, "P101 releases cube 7" },
		{ TAKE,    7, 202, "P202 takes authority of cube 7 (now neutral)" },
	};
	const uint32_t ZN = 7777;   // a zone the A2 driver never touches, so the demo starts neutral
	{ // clean slate for cube 7, regardless of prior runs
		FDBTransaction *tr = nullptr; fdb_database_create_transaction(g_db, &tr);
		uint8_t k[9]; const uint8_t tags[] = { 2, 4, 5, 9 };
		for (uint8_t tag : tags) { keybuf(k, tag, ZN, 7); fdb_transaction_clear(tr, k, 9); }
		FDBFuture *f = fdb_transaction_commit(tr); fdb_future_block_until_ready(f);
		fdb_future_destroy(f); fdb_transaction_destroy(tr);
	}
	int rc = 0;
	for (auto &s : steps) {
		int o = rpc(s.action, ZN, s.gid, s.player);
		printf("  %-46s -> %s\n", s.label, OUT_NAME[o]);
		if (o == OUT_ERR) rc = 1;
	}

	fz_quic_free(client); fz_quic_free(server); fz_ca_free(ca);
	fdb_database_destroy(g_db); fdb_stop_network(); pthread_join(g_net_thread, nullptr);
	return rc;
}
