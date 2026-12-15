// SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>
// SPDX-License-Identifier: MIT
//
// commit_ceiling.c - the transaction rate and latency of an FDB cluster through libfdb_c 8.0 (API 800),
// with K threads that each run one transaction after another. Three shapes, each a copy of the shape of
// one netphysd transaction:
//   write      blind set of one 36-byte value, then commit           (the tick write without lease mode)
//   read       read version + 3 reads, no commit                     (snapshotCube, once per awake cube per tick)
//   readwrite  read version + 3 reads + set + commit                 (one STATE push through rebacApply; the
//                                                                     fenced tick commit has 2 reads)
// Keys live under the prefix "t5-commit-ceiling/" and cycle over 1024 keys per thread, so the database does
// not grow. Several processes can run side by side with disjoint thread index ranges (first-thread); only
// a run whose first thread is 0 clears the prefix at the end.
//
//   commit_ceiling <cluster-file> <write|read|readwrite> <threads> <seconds> [first-thread]
//
// Prints one JSON line.
#define FDB_API_VERSION 800
#include <foundationdb/fdb_c.h>

#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

enum Shape { SHAPE_WRITE, SHAPE_READ, SHAPE_READWRITE };

static const char PREFIX[] = "t5-commit-ceiling/";
static const int KEYS_PER_THREAD = 1024;
static const int LATENCY_CAPACITY = 1 << 20;

struct Worker {
	pthread_t thread;
	FDBDatabase* database;
	enum Shape shape;
	int index;
	uint64_t deadlineNanoseconds;
	uint64_t transactions;
	uint64_t retries;
	uint32_t* latencyMicroseconds;
	int latencyCount;
};

static uint64_t monotonicNanoseconds(void) {
	struct timespec now;
	clock_gettime(CLOCK_MONOTONIC, &now);
	return (uint64_t)now.tv_sec * 1000000000ull + (uint64_t)now.tv_nsec;
}

static fdb_error_t waitFuture(FDBFuture* future) {
	fdb_error_t error = fdb_future_block_until_ready(future);
	if (error == 0) {
		error = fdb_future_get_error(future);
	}
	return error;
}

static int keyFor(char* buffer, size_t capacity, int thread, int slot) {
	return snprintf(buffer, capacity, "%s%03d/%04d", PREFIX, thread, slot);
}

// One transaction of the worker's shape; returns 0 when it committed (or, for reads, completed).
static fdb_error_t runOnce(FDBTransaction* transaction, struct Worker* worker, uint64_t counter) {
	char key[64];
	uint8_t value[36];
	memset(value, (int)(counter & 0xff), sizeof value);
	switch (worker->shape) {
	case SHAPE_READ:
	case SHAPE_READWRITE:
		for (int read = 0; read < 3; read++) {
			int length = keyFor(key, sizeof key, worker->index, (int)((counter + (uint64_t)read) % KEYS_PER_THREAD));
			FDBFuture* future = fdb_transaction_get(transaction, (const uint8_t*)key, length, 0);
			fdb_error_t error = waitFuture(future);
			fdb_future_destroy(future);
			if (error != 0) {
				return error;
			}
		}
		if (worker->shape == SHAPE_READ) {
			return 0;
		}
		break;
	case SHAPE_WRITE:
		break;
	}
	int length = keyFor(key, sizeof key, worker->index, (int)(counter % KEYS_PER_THREAD));
	fdb_transaction_set(transaction, (const uint8_t*)key, length, value, (int)sizeof value);
	FDBFuture* commit = fdb_transaction_commit(transaction);
	fdb_error_t error = waitFuture(commit);
	fdb_future_destroy(commit);
	return error;
}

static void* workerMain(void* argument) {
	struct Worker* worker = argument;
	FDBTransaction* transaction = NULL;
	if (fdb_database_create_transaction(worker->database, &transaction) != 0) {
		return NULL;
	}
	for (uint64_t counter = 0; monotonicNanoseconds() < worker->deadlineNanoseconds; counter++) {
		uint64_t start = monotonicNanoseconds();
		for (;;) {
			fdb_error_t error = runOnce(transaction, worker, counter);
			if (error == 0) {
				break;
			}
			worker->retries++;
			FDBFuture* retry = fdb_transaction_on_error(transaction, error);
			fdb_error_t fatal = waitFuture(retry);
			fdb_future_destroy(retry);
			if (fatal != 0) {
				fprintf(stderr, "commit_ceiling: %s\n", fdb_get_error(fatal));
				return NULL;
			}
		}
		fdb_transaction_reset(transaction);
		worker->transactions++;
		if (worker->latencyCount < LATENCY_CAPACITY) {
			worker->latencyMicroseconds[worker->latencyCount++] = (uint32_t)((monotonicNanoseconds() - start) / 1000);
		}
	}
	fdb_transaction_destroy(transaction);
	return NULL;
}

static void* networkMain(void* argument) {
	(void)argument;
	fdb_run_network();
	return NULL;
}

static int compareMicroseconds(const void* left, const void* right) {
	uint32_t a = *(const uint32_t*)left;
	uint32_t b = *(const uint32_t*)right;
	return (a > b) - (a < b);
}

static void clearPrefix(FDBDatabase* database) {
	FDBTransaction* transaction = NULL;
	if (fdb_database_create_transaction(database, &transaction) != 0) {
		return;
	}
	char end[sizeof PREFIX];
	memcpy(end, PREFIX, sizeof PREFIX);
	end[sizeof PREFIX - 2]++; // '/' -> '0': the end of the prefix range
	fdb_transaction_clear_range(
	    transaction, (const uint8_t*)PREFIX, (int)(sizeof PREFIX - 1), (const uint8_t*)end, (int)(sizeof PREFIX - 1));
	FDBFuture* commit = fdb_transaction_commit(transaction);
	waitFuture(commit);
	fdb_future_destroy(commit);
	fdb_transaction_destroy(transaction);
}

int main(int argc, char** argv) {
	if (argc != 5 && argc != 6) {
		fprintf(stderr,
		        "usage: commit_ceiling <cluster-file> <write|read|readwrite> <threads> <seconds> [first-thread]\n");
		return 64;
	}
	enum Shape shape = SHAPE_WRITE;
	if (strcmp(argv[2], "read") == 0) {
		shape = SHAPE_READ;
	} else if (strcmp(argv[2], "readwrite") == 0) {
		shape = SHAPE_READWRITE;
	} else if (strcmp(argv[2], "write") != 0) {
		fprintf(stderr, "commit_ceiling: unknown shape %s\n", argv[2]);
		return 64;
	}
	int threads = atoi(argv[3]);
	double seconds = atof(argv[4]);
	int firstThread = argc == 6 ? atoi(argv[5]) : 0;
	if (threads < 1 || firstThread < 0 || firstThread + threads > 999 || seconds <= 0.0) {
		fprintf(stderr, "commit_ceiling: thread indices must stay in 0..998 and seconds > 0\n");
		return 64;
	}
	if (fdb_select_api_version(FDB_API_VERSION) != 0 || fdb_setup_network() != 0) {
		fprintf(stderr, "commit_ceiling: cannot start the FDB client\n");
		return 1;
	}
	pthread_t network;
	pthread_create(&network, NULL, networkMain, NULL);
	FDBDatabase* database = NULL;
	if (fdb_create_database(argv[1], &database) != 0) {
		fprintf(stderr, "commit_ceiling: cannot open %s\n", argv[1]);
		return 1;
	}

	struct Worker* workers = calloc((size_t)threads, sizeof *workers);
	uint64_t start = monotonicNanoseconds();
	for (int index = 0; index < threads; index++) {
		workers[index].database = database;
		workers[index].shape = shape;
		workers[index].index = firstThread + index;
		workers[index].deadlineNanoseconds = start + (uint64_t)(seconds * 1e9);
		workers[index].latencyMicroseconds = malloc(sizeof(uint32_t) * (size_t)LATENCY_CAPACITY);
		pthread_create(&workers[index].thread, NULL, workerMain, &workers[index]);
	}
	uint64_t transactions = 0;
	uint64_t retries = 0;
	size_t latencyTotal = 0;
	for (int index = 0; index < threads; index++) {
		pthread_join(workers[index].thread, NULL);
		transactions += workers[index].transactions;
		retries += workers[index].retries;
		latencyTotal += (size_t)workers[index].latencyCount;
	}
	double elapsed = (double)(monotonicNanoseconds() - start) / 1e9;
	uint32_t* latencies = malloc(sizeof(uint32_t) * (latencyTotal > 0 ? latencyTotal : 1));
	size_t filled = 0;
	for (int index = 0; index < threads; index++) {
		memcpy(latencies + filled,
		       workers[index].latencyMicroseconds,
		       sizeof(uint32_t) * (size_t)workers[index].latencyCount);
		filled += (size_t)workers[index].latencyCount;
		free(workers[index].latencyMicroseconds);
	}
	qsort(latencies, filled, sizeof *latencies, compareMicroseconds);
	double median = filled > 0 ? latencies[filled / 2] / 1000.0 : 0.0;
	double p99 = filled > 0 ? latencies[(size_t)((double)(filled - 1) * 0.99)] / 1000.0 : 0.0;
	double maximum = filled > 0 ? latencies[filled - 1] / 1000.0 : 0.0;
	printf("{\"tool\":\"commit_ceiling\",\"shape\":\"%s\",\"threads\":%d,\"seconds\":%.2f,\"transactions\":%llu,"
	       "\"per_second\":%.1f,\"retries\":%llu,\"latency_ms_p50\":%.3f,\"latency_ms_p99\":%.3f,\"latency_ms_max\":%."
	       "3f}\n",
	       argv[2],
	       threads,
	       elapsed,
	       (unsigned long long)transactions,
	       (double)transactions / elapsed,
	       (unsigned long long)retries,
	       median,
	       p99,
	       maximum);
	if (firstThread == 0) {
		clearPrefix(database);
	}
	fdb_database_destroy(database);
	fdb_stop_network();
	pthread_join(network, NULL);
	free(latencies);
	free(workers);
	return 0;
}
