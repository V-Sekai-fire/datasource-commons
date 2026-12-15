// observe.cpp <cluster-file> <zones,csv> [seconds] [period-ms] -- the lab's server-side instrument.
// Every period it reads, at one fresh read version, each island's lease (owner, epoch, expiry), durable
// tick and world digest, and on every tick change the island's pose rows. It prints one TSV row per
// change, so a tick gap, an epoch bump, an owner change or a pose jump is timestamped to the
// millisecond. A failed or timed-out read prints an E row: an FDB outage is visible, never silent.
// Keys come from the fork's NetphysKeys.h, the one definition netphysd itself uses.
//
//   T mono_us real_ms zone owner epoch expiry_ms tick digest poses max_jump_um
//   E mono_us real_ms error description
#define FDB_API_VERSION 800
#include "foundationdb/fdb_c.h"
#include "fdbserver/netphys/NetphysKeys.h"

#include <chrono>
#include <cinttypes>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <string>
#include <thread>
#include <vector>

namespace {

constexpr uint8_t TF_TAG = 10;
constexpr uint8_t DIGEST_TAG = 11;
constexpr int TF_LEN = 36;

struct Island {
	uint32_t zone = 0;
	uint64_t owner = 0, epoch = 0, expiry = 0, tick = 0, digest = 0;
	bool seen = false;
	std::map<uint32_t, int64_t[3]> poses;
};

uint64_t monoUs() {
	return (uint64_t)std::chrono::duration_cast<std::chrono::microseconds>(
	           std::chrono::steady_clock::now().time_since_epoch())
	    .count();
}
uint64_t realMs() {
	return (uint64_t)std::chrono::duration_cast<std::chrono::milliseconds>(
	           std::chrono::system_clock::now().time_since_epoch())
	    .count();
}

fdb_error_t waitFor(FDBFuture* future) {
	fdb_error_t error = fdb_future_block_until_ready(future);
	return error ? error : fdb_future_get_error(future);
}

// One point read; returns the error (0 == ok) and fills value (empty when absent).
fdb_error_t getValue(FDBTransaction* txn, const std::string& key, std::string& value) {
	FDBFuture* future = fdb_transaction_get(txn, (const uint8_t*)key.data(), (int)key.size(), 0);
	fdb_error_t error = waitFor(future);
	if (!error) {
		fdb_bool_t present = 0;
		const uint8_t* bytes = nullptr;
		int length = 0;
		error = fdb_future_get_value(future, &present, &bytes, &length);
		value.assign(present ? (const char*)bytes : "", present ? (size_t)length : 0);
	}
	fdb_future_destroy(future);
	return error;
}

int64_t readI64LE(const uint8_t* bytes) {
	uint64_t value = 0;
	for (int b = 7; b >= 0; b--) {
		value = (value << 8) | bytes[b];
	}
	return (int64_t)value;
}

// Read the island's pose rows; returns the largest per-cube move since the previous read, in um.
fdb_error_t readPoses(FDBTransaction* txn, Island& island, uint64_t& maxJumpUm, int& count) {
	std::string begin = netphys::keys::authKey(TF_TAG, island.zone, 0);
	std::string end = netphys::keys::authKey(TF_TAG, island.zone + 1, 0);
	FDBFuture* future = fdb_transaction_get_range(txn,
	                                              (const uint8_t*)begin.data(), (int)begin.size(), 0, 1,
	                                              (const uint8_t*)end.data(), (int)end.size(), 0, 1,
	                                              0, 0, FDB_STREAMING_MODE_WANT_ALL, 1, 0, 0);
	fdb_error_t error = waitFor(future);
	maxJumpUm = 0;
	count = 0;
	if (!error) {
		const FDBKeyValue* rows = nullptr;
		int rowCount = 0;
		fdb_bool_t more = 0;
		error = fdb_future_get_keyvalue_array(future, &rows, &rowCount, &more);
		for (int i = 0; !error && i < rowCount; i++) {
			if (rows[i].key_length != 9 || rows[i].value_length < TF_LEN) {
				continue;
			}
			const uint8_t* key = (const uint8_t*)rows[i].key;
			uint32_t gid = ((uint32_t)key[5] << 24) | ((uint32_t)key[6] << 16) | ((uint32_t)key[7] << 8) | key[8];
			const uint8_t* tf = (const uint8_t*)rows[i].value;
			int64_t now[3] = { readI64LE(tf), readI64LE(tf + 8), readI64LE(tf + 16) };
			auto previous = island.poses.find(gid);
			if (previous != island.poses.end()) {
				for (int a = 0; a < 3; a++) {
					uint64_t move = (uint64_t)llabs(now[a] - previous->second[a]);
					maxJumpUm = move > maxJumpUm ? move : maxJumpUm;
				}
			}
			std::memcpy(island.poses[gid], now, sizeof now);
			count++;
		}
	}
	fdb_future_destroy(future);
	return error;
}

} // namespace

int main(int argc, char** argv) {
	if (argc < 3) {
		std::fprintf(stderr, "usage: observe <cluster-file> <zones,csv> [seconds] [period-ms]\n");
		return 64;
	}
	std::vector<Island> islands;
	for (char* token = std::strtok(argv[2], ","); token; token = std::strtok(nullptr, ",")) {
		Island island;
		island.zone = (uint32_t)std::strtoul(token, nullptr, 10);
		islands.push_back(island);
	}
	const double seconds = argc > 3 ? std::atof(argv[3]) : 0.0;
	const int periodMs = argc > 4 ? std::atoi(argv[4]) : 4;

	if (fdb_select_api_version(FDB_API_VERSION) || fdb_setup_network()) {
		std::fprintf(stderr, "observe: fdb network setup failed\n");
		return 1;
	}
	std::thread network([] { fdb_run_network(); });
	FDBDatabase* database = nullptr;
	if (fdb_create_database(argv[1], &database)) {
		std::fprintf(stderr, "observe: cannot open %s\n", argv[1]);
		return 1;
	}
	std::setvbuf(stdout, nullptr, _IOLBF, 0);
	std::printf("# T mono_us real_ms zone owner epoch expiry_ms tick digest poses max_jump_um\n"
	            "# E mono_us real_ms error description\n");
	const uint64_t start = monoUs();
	fdb_error_t lastError = 0;
	while (seconds <= 0 || (double)(monoUs() - start) < seconds * 1e6) {
		uint64_t pass = monoUs();
		FDBTransaction* txn = nullptr;
		fdb_database_create_transaction(database, &txn);
		int64_t timeoutMs = 1000; // a read stuck behind an FDB recovery reports 1031 instead of hanging
		fdb_transaction_set_option(txn, FDB_TR_OPTION_TIMEOUT, (const uint8_t*)&timeoutMs, 8);
		fdb_error_t error = 0;
		for (Island& island : islands) {
			std::string lease, tick, digest;
			error = getValue(txn, netphys::keys::leaseKey(island.zone), lease);
			if (!error) {
				error = getValue(txn, netphys::keys::leaseStateKey(island.zone), tick);
			}
			if (!error) {
				error = getValue(txn, netphys::keys::authKey(DIGEST_TAG, island.zone, 0), digest);
			}
			if (error) {
				break;
			}
			std::optional<netphys::keys::LeaseRecord> record = netphys::keys::parseLease(lease);
			uint64_t owner = record ? record->owner : 0, epoch = record ? record->epoch : 0;
			uint64_t durable = netphys::keys::parseU64(tick);
			if (island.seen && owner == island.owner && epoch == island.epoch && durable == island.tick) {
				continue;
			}
			uint64_t maxJumpUm = 0;
			int poses = 0;
			error = readPoses(txn, island, maxJumpUm, poses);
			if (error) {
				break;
			}
			island.seen = true;
			island.owner = owner;
			island.epoch = epoch;
			island.expiry = record ? record->expiry : 0;
			island.tick = durable;
			island.digest = netphys::keys::parseU64(digest);
			std::printf("T\t%" PRIu64 "\t%" PRIu64 "\t%u\t%" PRIu64 "\t%" PRIu64 "\t%" PRIu64 "\t%" PRIu64
			            "\t%016" PRIx64 "\t%d\t%" PRIu64 "\n",
			            monoUs(), realMs(), island.zone, owner, epoch, island.expiry, durable, island.digest, poses,
			            maxJumpUm);
		}
		fdb_transaction_destroy(txn);
		if (error != lastError) {
			std::printf("E\t%" PRIu64 "\t%" PRIu64 "\t%d\t%s\n", monoUs(), realMs(), error,
			            error ? fdb_get_error(error) : "reads ok again");
			lastError = error;
		}
		uint64_t spent = monoUs() - pass;
		if (spent < (uint64_t)periodMs * 1000) {
			std::this_thread::sleep_for(std::chrono::microseconds((uint64_t)periodMs * 1000 - spent));
		}
	}
	fdb_database_destroy(database);
	fdb_stop_network();
	network.join();
	return 0;
}
