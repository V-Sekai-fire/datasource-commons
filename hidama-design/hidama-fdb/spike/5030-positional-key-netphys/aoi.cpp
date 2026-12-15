// SPDX-License-Identifier: MIT
// aoi.cpp (spike 5030, axis c) — spatial neighbours land keyspace-adjacent under the positional
// Morton key, so an area-of-interest query is ONE range read; a hashed key scatters the same
// neighbours across the keyspace, so the same range read returns almost none of them.
//
// Against a live local fork FDB: write a dense grid of bodies in a zone under (1) the canonical
// positional key posKeyOfCode(zone, morton(pos)) and (2) a hashed key h(gid). Pick an octree prefix
// cell (PositionalKey.lean cellKeyRange == [posKeyOfCode base, posKeyOfCode base+W)). A SINGLE
// getRange over that interval returns exactly the cell's members (recall 1.0); the same-width key
// window on the hashed scheme returns a vanishing fraction.
#define FDB_API_VERSION 730
#include <foundationdb/fdb_c.h>
#include "positional_key.h"
#include <cstdint>
#include <cstdio>
#include <pthread.h>
#include <set>
#include <string>
#include <vector>

using namespace hidama::positional;

static FDBDatabase* g_db = nullptr;
static pthread_t g_net;
static void* netRun(void*) {
	(void)fdb_run_network();
	return nullptr;
}
static FDBFuture* wait1(FDBFuture* f) {
	(void)fdb_future_block_until_ready(f);
	return f;
}
static bool commitBatch(const std::vector<std::pair<std::string, std::string>>& p_kv) {
	for (int attempt = 0; attempt < 20; attempt++) {
		FDBTransaction* tr = nullptr;
		if (fdb_database_create_transaction(g_db, &tr)) {
			return false;
		}
		for (auto const& kv : p_kv) {
			fdb_transaction_set(tr,
			                    (const uint8_t*)kv.first.data(),
			                    (int)kv.first.size(),
			                    (const uint8_t*)kv.second.data(),
			                    (int)kv.second.size());
		}
		FDBFuture* cf = wait1(fdb_transaction_commit(tr));
		fdb_error_t e = fdb_future_get_error(cf);
		fdb_future_destroy(cf);
		if (e == 0) {
			fdb_transaction_destroy(tr);
			return true;
		}
		FDBFuture* of = wait1(fdb_transaction_on_error(tr, e));
		fdb_error_t oe = fdb_future_get_error(of);
		fdb_future_destroy(of);
		fdb_transaction_destroy(tr);
		if (oe) {
			return false;
		}
	}
	return false;
}

// One getRange over [lo, hi); return the set of keys read (handles the "more" continuation).
static std::set<std::string> rangeKeys(const std::string& p_lo, const std::string& p_hi) {
	std::set<std::string> out;
	FDBTransaction* tr = nullptr;
	if (fdb_database_create_transaction(g_db, &tr)) {
		return out;
	}
	std::string lo = p_lo;
	int iteration = 1;
	while (true) {
		FDBFuture* f = wait1(
		    fdb_transaction_get_range(tr,
		                              FDB_KEYSEL_FIRST_GREATER_OR_EQUAL((const uint8_t*)lo.data(), (int)lo.size()),
		                              FDB_KEYSEL_FIRST_GREATER_OR_EQUAL((const uint8_t*)p_hi.data(), (int)p_hi.size()),
		                              0,
		                              0,
		                              FDB_STREAMING_MODE_WANT_ALL,
		                              iteration++,
		                              0,
		                              0));
		if (fdb_future_get_error(f)) {
			fdb_future_destroy(f);
			break;
		}
		const FDBKeyValue* kv = nullptr;
		int n = 0;
		fdb_bool_t more = 0;
		fdb_future_get_keyvalue_array(f, &kv, &n, &more);
		for (int i = 0; i < n; i++) {
			out.insert(std::string((const char*)kv[i].key, kv[i].key_length));
		}
		if (!more || n == 0) {
			fdb_future_destroy(f);
			break;
		}
		lo = std::string((const char*)kv[n - 1].key, kv[n - 1].key_length);
		lo.push_back('\0'); // strictly after the last key
		fdb_future_destroy(f);
	}
	fdb_transaction_destroy(tr);
	return out;
}

// FNV-1a over gid → a scattered 32-bit hash key (the "random/hashed PK" the design warns against).
static uint32_t hashGid(uint32_t p_gid) {
	uint64_t h = 0xcbf29ce484222325ull;
	for (int i = 0; i < 4; i++) {
		h ^= (p_gid >> (8 * i)) & 0xff;
		h *= 0x100000001b3ull;
	}
	return (uint32_t)(h & 0x3FFFFFFFu); // 30-bit, same code space as Morton
}

int main() {
	const uint32_t ZONE = 909;
	const int GRID = 40; // 40^3 = 64000 bodies on a lattice in [0,1023]^3

	if (fdb_select_api_version(730) || fdb_setup_network()) {
		return 1;
	}
	pthread_create(&g_net, nullptr, netRun, nullptr);
	if (fdb_create_database(getenv("FDB_CLUSTER_FILE"), &g_db)) {
		return 1;
	}
	std::string val(36, '\0');

	// ── populate a lattice; remember each body's normalized coords and gid ────────────────────────
	std::printf("populating %d^3 = %d bodies on a spatial lattice...\n", GRID, GRID * GRID * GRID);
	std::vector<std::pair<std::string, std::string>> posBatch, hashBatch;
	struct Body {
		uint32_t nx, ny, nz, code, gid;
	};
	std::vector<Body> bodies;
	uint32_t gid = 0;
	for (int ix = 0; ix < GRID; ix++) {
		for (int iy = 0; iy < GRID; iy++) {
			for (int iz = 0; iz < GRID; iz++) {
				uint32_t nx = (uint32_t)(ix * 1023 / (GRID - 1));
				uint32_t ny = (uint32_t)(iy * 1023 / (GRID - 1));
				uint32_t nz = (uint32_t)(iz * 1023 / (GRID - 1));
				uint32_t code = morton3D(nx, ny, nz);
				bodies.push_back({ nx, ny, nz, code, gid });
				posBatch.emplace_back(posKeyOfCode(ZONE, code), val);
				hashBatch.emplace_back(posKeyOfCode(ZONE + 1, hashGid(gid)), val); // hashed, separate zone
				gid++;
				if (posBatch.size() >= 500) {
					commitBatch(posBatch);
					commitBatch(hashBatch);
					posBatch.clear();
					hashBatch.clear();
				}
			}
		}
	}
	if (!posBatch.empty()) {
		commitBatch(posBatch);
		commitBatch(hashBatch);
	}

	// ── pick a depth-6 prefix cell around a central body; one range read of its [base, base+W) ────
	uint32_t depth = 3;
	uint32_t centre = morton3D(512, 512, 512);
	std::string lo, hi;
	cellKeyRange(ZONE, centre, depth, lo, hi);
	uint32_t base = prefixBase(centre, depth), w = codeWidth(depth);

	// ground truth: bodies whose code is in [base, base+W)
	std::set<uint32_t> truthGids;
	for (Body const& b : bodies) {
		if (b.code >= base && b.code < base + w) {
			truthGids.insert(b.gid);
		}
	}
	std::set<std::string> posHit = rangeKeys(lo, hi);
	// recall: of the true members, how many did the single positional range read return?
	int posFound = 0;
	for (Body const& b : bodies) {
		if (truthGids.count(b.gid) && posHit.count(posKeyOfCode(ZONE, b.code))) {
			posFound++;
		}
	}

	// the SAME-width key window on the hashed scheme: count how many of the same true members land in it
	std::string hlo, hhi;
	cellKeyRange(ZONE + 1, hashGid(*truthGids.begin()), depth, hlo, hhi); // an equal-width hashed window
	std::set<std::string> hashHit = rangeKeys(hlo, hhi);
	int hashFound = 0;
	for (uint32_t g : truthGids) {
		if (hashHit.count(posKeyOfCode(ZONE + 1, hashGid(g)))) {
			hashFound++;
		}
	}

	std::printf("\n== axis c: AOI prefix cell (depth %u, W=%u codes) around body at (512,512,512) ==\n", depth, w);
	std::printf("  true cell members (spatial neighbours): %d\n", (int)truthGids.size());
	std::printf("  positional ONE range read [base, base+W): returned %d keys, %d of them the true members\n",
	            (int)posHit.size(),
	            posFound);
	std::printf("  recall    = %.3f  precision = %.3f\n",
	            (double)posFound / (int)truthGids.size(),
	            posHit.empty() ? 0.0 : (double)posFound / (int)posHit.size());
	std::printf("  hashed-key equal-width window: returned %d keys, %d of the same neighbours (scattered)\n",
	            (int)hashHit.size(),
	            hashFound);
	std::printf("  hashed recall = %.3f  (a hashed PK cannot answer an AOI range read)\n",
	            (double)hashFound / (int)truthGids.size());

	bool pass = truthGids.size() > 0 && posFound == (int)truthGids.size() && posFound == (int)posHit.size() &&
	            hashFound < posFound;
	std::printf("\nRESULT: %s\n", pass ? "PASS" : "FAIL");

	fdb_database_destroy(g_db);
	(void)fdb_stop_network();
	pthread_join(g_net, nullptr);
	return pass ? 0 : 1;
}
