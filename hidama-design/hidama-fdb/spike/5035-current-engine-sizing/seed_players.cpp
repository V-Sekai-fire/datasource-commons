// SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>
// SPDX-License-Identifier: MIT
//
// seed_players.cpp - make the load client's bot players members of a zone that may grab cubes, with the
// same REBAC facts the fork's seed tool writes for players 101 and 202 (and the same tuple codec,
// netphys::releng::encodeTuple). The zone itself (cube rows, centroid, guest ELF) comes from the fork's
// seed tool.
//
//   seed_players <cluster-file> <zone> <first-player> <count>
#define FDB_API_VERSION 800
#include "foundationdb/fdb_c.h"

#include "fdbserver/netphys/RelEngine.h"

#include <cstdio>
#include <cstdlib>
#include <pthread.h>
#include <string>

namespace {

// Wait for a future; its error, or the error of the wait itself.
fdb_error_t waitFuture(FDBFuture* p_future) {
	fdb_error_t error = fdb_future_block_until_ready(p_future);
	if (error == 0) {
		error = fdb_future_get_error(p_future);
	}
	fdb_future_destroy(p_future);
	return error;
}

void* runNetwork(void*) {
	fdb_error_t error = fdb_run_network();
	if (error != 0) {
		std::fprintf(stderr, "seed_players: %s\n", fdb_get_error(error));
	}
	return nullptr;
}

} // namespace

int main(int argc, char** argv) {
	if (argc != 5) {
		std::fprintf(stderr, "usage: seed_players <cluster-file> <zone> <first-player> <count>\n");
		return 64;
	}
	std::string zone = std::to_string(std::strtoul(argv[2], nullptr, 10));
	unsigned long firstPlayer = std::strtoul(argv[3], nullptr, 10);
	unsigned long count = std::strtoul(argv[4], nullptr, 10);
	if (fdb_select_api_version(FDB_API_VERSION) != 0 || fdb_setup_network() != 0) {
		return 1;
	}
	pthread_t network;
	pthread_create(&network, nullptr, runNetwork, nullptr);
	FDBDatabase* database = nullptr;
	if (fdb_create_database(argv[1], &database) != 0) {
		return 1;
	}
	FDBTransaction* transaction = nullptr;
	if (fdb_database_create_transaction(database, &transaction) != 0) {
		return 1;
	}
	for (fdb_error_t error = 1; error != 0;) {
		for (unsigned long player = firstPlayer; player < firstPlayer + count; player++) {
			std::string name = std::to_string(player);
			for (netphys::ByteString const& key :
			     { netphys::releng::encodeTuple({ "edb", "member", name, zone }),
			       netphys::releng::encodeTuple({ "edbr", "member", zone, name }),
			       netphys::releng::encodeTuple({ "edb", "may_grab", name, "cube" }),
			       netphys::releng::encodeTuple({ "edbr", "may_grab", "cube", name }) }) {
				fdb_transaction_set(transaction, (const uint8_t*)key.data(), (int)key.size(), (const uint8_t*)"", 0);
			}
		}
		error = waitFuture(fdb_transaction_commit(transaction));
		if (error != 0) {
			fdb_error_t fatal = waitFuture(fdb_transaction_on_error(transaction, error));
			if (fatal != 0) {
				std::fprintf(stderr, "seed_players: %s\n", fdb_get_error(fatal));
				return 1;
			}
		}
	}
	fdb_transaction_destroy(transaction);
	std::printf("seeded players %lu..%lu as members of zone %s that may grab cubes\n",
	            firstPlayer,
	            firstPlayer + count - 1,
	            zone.c_str());
	fdb_database_destroy(database);
	if (fdb_stop_network() != 0) {
		return 1;
	}
	pthread_join(network, nullptr);
	return 0;
}
