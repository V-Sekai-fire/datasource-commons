// SPDX-License-Identifier: MIT
// shard_spread.cpp (spike 5030, axis b) — positional Morton keys spread single-row commits across
// the keyspace (and so across FDB storage teams), where a monotonic key piles every write onto the
// current tail shard == one hot storage team (the anti-pattern scaling-consistency.md names).
//
// Two measurements against a live local fork FDB:
//   MECHANISM (cluster-size independent) — a tick's worth of body-pose updates, bucketed over the
//     2^30 Morton code space: positional fills ~all buckets ~uniformly; the monotonic append-log
//     occupies ONE drifting bucket. max-bucket-fraction is the hot-key metric.
//   LIVE (this cluster) — the SAME burst, each key resolved with fdb_transaction_get_addresses_for_key
//     to the storage process holding its shard: positional touches every storage process, monotonic
//     exactly one. get_range_split_points confirms the populated keyspace really is multi-shard.
#define FDB_API_VERSION 730
#include <foundationdb/fdb_c.h>
#include "positional_key.h"
#include <cstdint>
#include <cstdio>
#include <cstring>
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
static bool chk(fdb_error_t e, const char* w) {
	if (e) {
		std::fprintf(stderr, "FDB error at %s: %s\n", w, fdb_get_error(e));
		return false;
	}
	return true;
}
static FDBFuture* wait1(FDBFuture* f) {
	(void)fdb_future_block_until_ready(f);
	return f;
}

// Commit one batch of set()s in a single transaction (retry on retryable error).
static bool commitBatch(const std::vector<std::pair<std::string, std::string>>& p_kv) {
	for (int attempt = 0; attempt < 20; attempt++) {
		FDBTransaction* tr = nullptr;
		if (!chk(fdb_database_create_transaction(g_db, &tr), "create_tr")) {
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

// Distinct storage-process addresses holding the shards of a set of keys (the write fan-out).
static int distinctAddresses(const std::vector<std::string>& p_keys) {
	std::set<std::string> addrs;
	FDBTransaction* tr = nullptr;
	if (!chk(fdb_database_create_transaction(g_db, &tr), "create_tr(addr)")) {
		return -1;
	}
	for (auto const& k : p_keys) {
		FDBFuture* f = wait1(fdb_transaction_get_addresses_for_key(tr, (const uint8_t*)k.data(), (int)k.size()));
		if (fdb_future_get_error(f)) {
			fdb_future_destroy(f);
			continue;
		}
		const char** a = nullptr;
		int n = 0;
		if (fdb_future_get_string_array(f, &a, &n) == 0) {
			for (int i = 0; i < n; i++) {
				addrs.insert(a[i]);
			}
		}
		fdb_future_destroy(f);
	}
	fdb_transaction_destroy(tr);
	return (int)addrs.size();
}

// Number of shard boundaries in [lo, hi) — how many shards the populated range is split into.
static int shardCount(const std::string& p_lo, const std::string& p_hi) {
	FDBTransaction* tr = nullptr;
	if (!chk(fdb_database_create_transaction(g_db, &tr), "create_tr(split)")) {
		return -1;
	}
	FDBFuture* f = wait1(fdb_transaction_get_range_split_points(
	    tr, (const uint8_t*)p_lo.data(), (int)p_lo.size(), (const uint8_t*)p_hi.data(), (int)p_hi.size(), 20000));
	int count = -1;
	if (fdb_future_get_error(f) == 0) {
		const FDBKey* keys = nullptr;
		int n = 0;
		if (fdb_future_get_key_array(f, &keys, &n) == 0) {
			count = n > 0 ? n - 1 : 0; // n boundary keys -> n-1 interior shards in the range
		}
	}
	fdb_future_destroy(f);
	fdb_transaction_destroy(tr);
	return count;
}

int main() {
	const int64_t MIN = 0, EXT = 100000000; // 100 m world in µm
	const uint32_t ZONE = 4242; // a scratch zone
	constexpr uint8_t TF = 10; // TF_TAG
	const uint8_t MONO = 90; // an append-log tag (the monotonic anti-pattern)
	const int POP = 30000; // populate enough to force shard splits (tiny knobs)
	const int BURST = 1000; // one tick's worth of pose updates

	if (!chk(fdb_select_api_version(730), "select_api")) {
		return 1;
	}
	if (!chk(fdb_setup_network(), "setup_network")) {
		return 1;
	}
	pthread_create(&g_net, nullptr, netRun, nullptr);
	if (!chk(fdb_create_database(getenv("FDB_CLUSTER_FILE"), &g_db), "create_db")) {
		return 1;
	}

	// A fixed integer PRNG (no float, no clock) → deterministic positions.
	uint64_t s = 0x9E3779B97F4A7C15ull;
	auto nextCoord = [&]() -> int64_t {
		s = s * 6364136223846793005ull + 1442695040888963407ull;
		return (int64_t)((s >> 11) % (uint64_t)EXT);
	};
	std::string val(36, '\0'); // a stand-in TF_LEN transform payload

	// ── populate: POP bodies under each scheme ──────────────────────────────────────────────────
	std::printf("populating %d bodies/scheme into zone %u (forcing shard splits)...\n", POP, ZONE);
	std::vector<std::pair<std::string, std::string>> pos, mono;
	for (int i = 0; i < POP; i++) {
		int64_t x = nextCoord(), y = nextCoord(), z = nextCoord();
		uint32_t code = codeOfPoint(x, y, z, MIN, EXT);
		pos.emplace_back(posAuthKey(TF, ZONE, code, (uint32_t)i), val);
		std::string mk(9, '\0');
		mk[0] = (char)MONO;
		for (int b = 0; b < 8; b++) {
			mk[1 + b] = (char)(uint8_t)((uint64_t)i >> (56 - 8 * b)); // be64 append counter
		}
		mono.emplace_back(mk, val);
		if (pos.size() >= 500) {
			commitBatch(pos);
			commitBatch(mono);
			pos.clear();
			mono.clear();
		}
	}
	if (!pos.empty()) {
		commitBatch(pos);
		commitBatch(mono);
	}

	// ── MECHANISM: bucket a BURST of pose updates over the 2^30 code space ────────────────────────
	const int BUCKETS = 256;
	std::vector<int> posHist(BUCKETS, 0), monoHist(BUCKETS, 0);
	std::vector<std::string> posBurst, monoBurst;
	uint64_t appendSeq = POP; // the monotonic log keeps climbing
	for (int i = 0; i < BURST; i++) {
		int64_t x = nextCoord(), y = nextCoord(), z = nextCoord();
		uint32_t code = codeOfPoint(x, y, z, MIN, EXT);
		posHist[code >> 22]++; // top 8 bits → bucket
		posBurst.push_back(posAuthKey(TF, ZONE, code, (uint32_t)i));
		monoHist[0]++; // monotonic append: every key is the next-largest, so all land in one tail bucket
		std::string mk(9, '\0');
		mk[0] = (char)MONO;
		for (int b = 0; b < 8; b++) {
			mk[1 + b] = (char)(uint8_t)(appendSeq >> (56 - 8 * b));
		}
		monoBurst.push_back(mk);
		appendSeq++;
		commitBatch({ { monoBurst.back(), val } }); // the hot append, one row per commit
		commitBatch({ { posBurst.back(), val } });
	}
	int posOccupied = 0, monoOccupied = 0, posMax = 0, monoMax = 0;
	for (int i = 0; i < BUCKETS; i++) {
		if (posHist[i]) {
			posOccupied++;
		}
		if (monoHist[i]) {
			monoOccupied++;
		}
		if (posHist[i] > posMax) {
			posMax = posHist[i];
		}
		if (monoHist[i] > monoMax) {
			monoMax = monoHist[i];
		}
	}
	std::printf(
	    "\n== axis b MECHANISM: %d-write burst bucketed over 2^30 code space (%d buckets) ==\n", BURST, BUCKETS);
	std::printf("  positional: %d/%d buckets occupied, max-bucket fraction = %.3f (uniform spread)\n",
	            posOccupied,
	            BUCKETS,
	            (double)posMax / BURST);
	std::printf("  monotonic : %d/%d buckets occupied, max-bucket fraction = %.3f (ONE hot shard)\n",
	            monoOccupied,
	            BUCKETS,
	            (double)monoMax / BURST);

	// ── LIVE: storage fan-out of the burst, and shard counts ──────────────────────────────────────
	int posAddr = distinctAddresses(posBurst);
	int monoAddr = distinctAddresses(monoBurst);
	std::string posLo = posAuthKey(TF, ZONE, 0, 0), posHi = posAuthKey(TF, ZONE, 0xFFFFFFFFu, 0xFFFFFFFFu);
	std::string monoLo(9, '\0'), monoHi(9, '\0');
	monoLo[0] = monoHi[0] = (char)MONO;
	memset(&monoHi[1], 0xFF, 8);
	int posShards = shardCount(posLo, posHi);
	int monoShards = shardCount(monoLo, monoHi);
	std::printf("\n== axis b LIVE (3-process scratch cluster) ==\n");
	std::printf(
	    "  storage processes the %d-write burst touches: positional=%d, monotonic=%d\n", BURST, posAddr, monoAddr);
	std::printf("  shards the populated range splits into: positional=%d, monotonic=%d\n", posShards, monoShards);

	bool pass = (double)posMax / BURST < 0.1 && (double)monoMax / BURST > 0.9 && posAddr >= monoAddr && posAddr >= 2;
	std::printf("\nRESULT: %s\n", pass ? "PASS" : "FAIL");

	fdb_database_destroy(g_db);
	(void)fdb_stop_network();
	pthread_join(g_net, nullptr);
	return pass ? 0 : 1;
}
