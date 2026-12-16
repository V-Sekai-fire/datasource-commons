/*
 * fdb_layer_fdb.cpp
 *
 * This source file is part of the FoundationDB open source project
 *
 * Copyright 2013-2026 Apple Inc. and the FoundationDB project authors
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

// The world in FoundationDB over NativeAPI (the Flow C++ client) on the server's own g_network. The server
// is a single-threaded Flow process, so the commit path is awaited (Future), never blocked: start() stages a
// block's mutations and kicks off commit(), finish() co_awaits the result. Keys are the real Tuple layer, so
// a sibling layer over the same cluster addresses the identical ("tidepool", kind, id) row.
#include "fdb_layer.hpp"

#include "fdbclient/NativeAPI.h"
#include "fdbclient/Tuple.h"
#include "flow/ApiVersion.h"
#include "flow/genericactors.h"

#include <chrono>
#include <cstring>

namespace {

StringRef sr(const char* s) {
	return StringRef(reinterpret_cast<const uint8_t*>(s), (int)std::strlen(s));
}

int64_t nowNanoseconds() {
	return std::chrono::duration_cast<std::chrono::nanoseconds>(std::chrono::steady_clock::now().time_since_epoch())
	    .count();
}

// The successor of a byte string: the smallest key not under its prefix, for a half-open subspace range.
std::string nextPrefix(std::string s) {
	while (!s.empty() && (unsigned char)s.back() == 0xFF)
		s.pop_back();
	if (!s.empty())
		s.back() = (char)((unsigned char)s.back() + 1);
	return s;
}

Key makeKey(const std::string& s) {
	return Key(StringRef(reinterpret_cast<const uint8_t*>(s.data()), (int)s.size()));
}

// The whole ("tidepool",) subspace: pack("tidepool") alone, a prefix of every ("tidepool", kind, id) key.
std::string subspacePrefix() {
	Tuple tuple;
	tuple.append(sr("tidepool"), /*utf8=*/true);
	return tuple.pack().toString();
}

bool cancelled(const Error& e) {
	return e.code() == error_code_actor_cancelled;
}

} // namespace

std::string tuple_key(const char* kind, int64_t id) {
	// Text elements are Tuple UTF8 strings (type code 0x02), matching how the Python and other bindings pack a
	// str, so a sibling layer addressing ("tidepool", kind, id) lands on the same keys. A byte string (0x01)
	// would sort apart and the layers would silently miss each other. The int64 id element is
	// binding-independent.
	Tuple tuple;
	tuple.append(sr("tidepool"), /*utf8=*/true);
	tuple.append(StringRef(reinterpret_cast<const uint8_t*>(kind), (int)std::strlen(kind)), /*utf8=*/true);
	if (id >= 0)
		tuple.append((int64_t)id);
	return tuple.pack().toString();
}

// ---- BlockTxn: stage a tick's mutations as ("tidepool", kind, id) rows ----

void BlockTxn::set_block(uint32_t b, std::string packed) {
	ops_.push_back({ false, tuple_key("block", b), std::move(packed) });
}
void BlockTxn::clear_blocks_from(uint32_t b) {
	ops_.push_back({ true, tuple_key("block", b), nextPrefix(tuple_key("block")) });
}
void BlockTxn::clear_block_range(uint32_t lo, uint32_t hi) {
	ops_.push_back({ true, tuple_key("block", lo), tuple_key("block", hi) });
}
void BlockTxn::set_bar(int proc, uint32_t tick) {
	std::string value((const char*)&tick, 4);
	ops_.push_back({ false, tuple_key("bar", proc), std::move(value) });
}
void BlockTxn::guard_cells(int, uint32_t lo, uint32_t hi) {
	ranges_.push_back({ tuple_key("cell", lo), tuple_key("cell", (int64_t)hi + 1) });
}
void BlockTxn::set_prow(uint32_t id, const uint8_t* row40) {
	ops_.push_back({ false, tuple_key("prow", id), std::string((const char*)row40, 40) });
}
void BlockTxn::clear_prow(uint32_t id) {
	ops_.push_back({ true, tuple_key("prow", id), "" });
}
void BlockTxn::set_name(uint32_t id, const std::string& name) {
	ops_.push_back({ false, tuple_key("name", id), name });
}
void BlockTxn::clear_name(uint32_t id) {
	ops_.push_back({ true, tuple_key("name", id), "" });
}
void BlockTxn::set_tick(const uint8_t* row, size_t n) {
	ops_.push_back({ false, tuple_key("tick"), std::string((const char*)row, n) });
}

// ---- FdbLayer ----

bool FdbLayer::open(const std::string& cluster_file, int) {
	try {
		db_ = Database::createDatabase(cluster_file, ApiVersion::LATEST_VERSION);
		return true;
	} catch (Error&) {
		return false;
	}
}

void FdbLayer::applyMutations(BlockTxn& b) {
	Transaction& transaction = *b.tr_;
	for (BlockTxn::Op& op : b.ops_) {
		KeyRef key(reinterpret_cast<const uint8_t*>(op.key.data()), (int)op.key.size());
		if (!op.clear) {
			transaction.set(key, ValueRef(reinterpret_cast<const uint8_t*>(op.val.data()), (int)op.val.size()));
			// The written key as a read-conflict range [key, key\x00): two blocks of one colour that write
			// it are then refused (read-write conflict), which write-conflict ranges alone would not give.
			std::string after = op.key;
			after.push_back('\0');
			transaction.addReadConflictRange(
			    KeyRangeRef(key, KeyRef(reinterpret_cast<const uint8_t*>(after.data()), (int)after.size())));
		} else if (op.val.empty()) {
			transaction.clear(key);
		} else {
			transaction.clear(
			    KeyRangeRef(key, KeyRef(reinterpret_cast<const uint8_t*>(op.val.data()), (int)op.val.size())));
		}
	}
	for (std::pair<std::string, std::string>& range : b.ranges_) {
		KeyRangeRef cells(KeyRef(reinterpret_cast<const uint8_t*>(range.first.data()), (int)range.first.size()),
		                  KeyRef(reinterpret_cast<const uint8_t*>(range.second.data()), (int)range.second.size()));
		transaction.addReadConflictRange(cells);
		transaction.addWriteConflictRange(cells);
	}
}

void FdbLayer::start(BlockTxn& b, int64_t rv) {
	b.tr_ = std::make_shared<Transaction>(db_);
	b.rv_ = rv;
	if (commit_timeout_ms > 0) {
		int64_t ms = commit_timeout_ms; // FDB integer options are little-endian bytes
		b.tr_->setOption(FDBTransactionOptions::TIMEOUT, StringRef(reinterpret_cast<const uint8_t*>(&ms), sizeof ms));
	}
	if (rv >= 0)
		b.tr_->setVersion((Version)rv);
	applyMutations(b);
	++attempts_seen_;
	b.commit_ = b.tr_->commit();
}

Future<bool> FdbLayer::finish(BlockTxn& b) {
	if (!b.tr_)
		co_return true;
	int attempt = 0;
	while (true) {
		Error caught = success();
		bool failed = false;
		try {
			co_await b.commit_;
		} catch (Error& e) {
			if (cancelled(e))
				throw;
			caught = e;
			failed = true;
		}
		if (!failed) {
			++commits;
			Version committed = b.tr_->getCommittedVersion();
			if ((int64_t)committed > committed_max) {
				committed_max = (int64_t)committed;
				committed_at_ns = nowNanoseconds();
			}
			co_return true;
		}
		// A colour-rv block refused for conflict: the colouring is FDB's to enforce and it did its job. Retrying
		// at a fresh read version would let the later writer win and hide the split brain plant_ exists to prove.
		if (caught.code() == error_code_not_committed) {
			++colour_conflicts;
			if (b.rv_ >= 0) {
				++failures;
				++gave_up;
				co_return false;
			}
		}
		if (no_retry || ++attempt > 100) {
			++failures;
			++gave_up;
			co_return false;
		}
		bool onErrorFailed = false;
		try {
			co_await b.tr_->onError(caught);
		} catch (Error& e) {
			if (cancelled(e))
				throw;
			onErrorFailed = true;
		}
		if (onErrorFailed) {
			++failures;
			++gave_up;
			co_return false;
		}
		++retries;
		// onError reset the transaction; restage. We do not re-pin the colour read version: a retry here is for a
		// non-conflict error (a conflict on a colour block already returned above), where a fresh version is correct.
		applyMutations(b);
		b.commit_ = b.tr_->commit();
	}
}

Future<Void> FdbLayer::reset() {
	Transaction transaction(db_);
	Key begin = makeKey(subspacePrefix());
	Key end = strinc(begin);
	while (true) {
		Error caught = success();
		bool failed = false;
		try {
			transaction.clear(KeyRangeRef(begin, end));
			co_await transaction.commit();
			co_return;
		} catch (Error& e) {
			if (cancelled(e))
				throw;
			caught = e;
			failed = true;
		}
		if (failed) {
			bool onErrorFailed = false;
			try {
				co_await transaction.onError(caught);
			} catch (Error& e) {
				if (cancelled(e))
					throw;
				onErrorFailed = true;
			}
			if (onErrorFailed)
				throw caught;
		}
	}
}

Future<FdbLayer::Warm> FdbLayer::warm(double min_s, double max_s, int streak, double max_ms) {
	double started = now();
	Warm result{ 0.0, 0.0, 0, false };
	int consecutive = 0;
	while (now() - started < max_s) {
		Transaction transaction(db_);
		double before = now();
		Error caught = success();
		bool failed = false;
		try {
			uint8_t zero[32] = { 0 };
			for (int i = 0; i < 256; i++)
				transaction.set(makeKey(tuple_key("warm", i)), ValueRef(zero, 32));
			co_await transaction.commit();
		} catch (Error& e) {
			if (cancelled(e))
				throw;
			caught = e;
			failed = true;
		}
		if (failed) {
			try {
				co_await transaction.onError(caught);
			} catch (Error& e) {
				if (cancelled(e))
					throw;
			}
			co_await delay(0.05);
			continue;
		}
		double ms = (now() - before) * 1000.0;
		result.commits++;
		if (ms > result.worst_ms)
			result.worst_ms = ms;
		if (ms <= max_ms) {
			if (++consecutive >= streak && now() - started >= min_s) {
				result.settled = true;
				break;
			}
		} else
			consecutive = 0;
		co_await delay(0.05);
	}
	result.secs = now() - started;
	Transaction cleanup(db_);
	std::string prefix = tuple_key("warm");
	Key begin = makeKey(prefix);
	Key end = strinc(begin);
	try {
		cleanup.clear(KeyRangeRef(begin, end));
		co_await cleanup.commit();
	} catch (Error& e) {
		if (cancelled(e))
			throw;
	}
	co_return result;
}

Future<int64_t> FdbLayer::read_version() {
	Transaction transaction(db_);
	Version version = co_await transaction.getReadVersion();
	co_return (int64_t) version;
}

Future<uint32_t> FdbLayer::read_bar_min(const char* kind, int nproc) {
	Transaction transaction(db_);
	uint32_t minimum = UINT32_MAX;
	try {
		for (int proc = 0; proc < nproc; proc++) {
			Optional<Value> value = co_await transaction.get(makeKey(tuple_key(kind, proc)));
			if (!value.present())
				co_return 0;
			uint32_t tick;
			std::memcpy(&tick, value.get().begin(), 4);
			if (tick < minimum)
				minimum = tick;
		}
	} catch (Error& e) {
		if (cancelled(e))
			throw;
		co_return 0;
	}
	co_return minimum;
}

Future<Void> FdbLayer::set_read_bar(int proc, uint32_t tick) {
	Transaction transaction(db_);
	uint8_t bytes[4];
	std::memcpy(bytes, &tick, 4);
	while (true) {
		Error caught = success();
		bool failed = false;
		try {
			transaction.set(makeKey(tuple_key("rbar", proc)), ValueRef(bytes, 4));
			co_await transaction.commit();
			co_return;
		} catch (Error& e) {
			if (cancelled(e))
				throw;
			caught = e;
			failed = true;
		}
		if (failed) {
			bool onErrorFailed = false;
			try {
				co_await transaction.onError(caught);
			} catch (Error& e) {
				if (cancelled(e))
					throw;
				onErrorFailed = true;
			}
			if (onErrorFailed)
				co_return;
		}
	}
}

Future<bool> FdbLayer::commit_prows(int proc,
                                    uint32_t tick,
                                    const std::vector<std::pair<uint32_t, const uint8_t*>>& rows,
                                    const std::vector<uint32_t>& gone) {
	Transaction transaction(db_);
	uint8_t bar[4];
	std::memcpy(bar, &tick, 4);
	while (true) {
		Error caught = success();
		bool failed = false;
		try {
			for (const std::pair<uint32_t, const uint8_t*>& row : rows)
				transaction.set(makeKey(tuple_key("prow", row.first)), ValueRef(row.second, 40));
			for (uint32_t id : gone)
				transaction.clear(makeKey(tuple_key("prow", id)));
			transaction.set(makeKey(tuple_key("bar", proc)), ValueRef(bar, 4));
			co_await transaction.commit();
			co_return true;
		} catch (Error& e) {
			if (cancelled(e))
				throw;
			caught = e;
			failed = true;
		}
		if (failed) {
			bool onErrorFailed = false;
			try {
				co_await transaction.onError(caught);
			} catch (Error& e) {
				if (cancelled(e))
					throw;
				onErrorFailed = true;
			}
			if (onErrorFailed)
				co_return false;
		}
	}
}

Future<Void> FdbLayer::mark_ready() {
	Transaction transaction(db_);
	uint8_t one = 1;
	while (true) {
		Error caught = success();
		bool failed = false;
		try {
			transaction.set(makeKey(tuple_key("ready")), ValueRef(&one, 1));
			co_await transaction.commit();
			co_return;
		} catch (Error& e) {
			if (cancelled(e))
				throw;
			caught = e;
			failed = true;
		}
		if (failed) {
			bool onErrorFailed = false;
			try {
				co_await transaction.onError(caught);
			} catch (Error& e) {
				if (cancelled(e))
					throw;
				onErrorFailed = true;
			}
			if (onErrorFailed)
				co_return;
		}
	}
}

Future<bool> FdbLayer::wait_ready(double secs) {
	double deadline = now() + secs;
	while (now() < deadline) {
		Transaction transaction(db_);
		try {
			Optional<Value> value = co_await transaction.get(makeKey(tuple_key("ready")));
			if (value.present())
				co_return true;
		} catch (Error& e) {
			if (cancelled(e))
				throw;
		}
		co_await delay(0.05);
	}
	co_return false;
}

Future<bool> FdbLayer::read_block(uint32_t b, std::string& out) {
	out.clear();
	Transaction transaction(db_);
	Optional<Value> value;
	bool failed = false;
	try {
		value = co_await transaction.get(makeKey(tuple_key("block", b)));
	} catch (Error& e) {
		if (cancelled(e))
			throw;
		failed = true;
	}
	if (failed)
		co_return false;
	if (value.present())
		out.assign((const char*)value.get().begin(), value.get().size());
	co_return true;
}

Future<bool> FdbLayer::read_world(std::string& out) {
	out.clear();
	Transaction transaction(db_);
	Key begin = makeKey(tuple_key("block"));
	Key end = strinc(begin);
	try {
		// The gate's world is small (16 blocks of tiny values), so one unlimited read returns it whole; the
		// audit this serves is the only reader, and a production reader of the union world would page on .more.
		RangeResult result = co_await transaction.getRange(KeyRangeRef(begin, end), GetRangeLimits(), Snapshot::True);
		for (const KeyValueRef& kv : result)
			out.append((const char*)kv.value.begin(), kv.value.size());
	} catch (Error& e) {
		if (cancelled(e))
			throw;
		co_return false;
	}
	co_return true;
}

Future<bool> FdbLayer::read_prows(std::string& out) {
	out.clear();
	Transaction transaction(db_);
	Key begin = makeKey(tuple_key("prow"));
	Key end = strinc(begin);
	try {
		RangeResult result = co_await transaction.getRange(KeyRangeRef(begin, end), GetRangeLimits(), Snapshot::True);
		for (const KeyValueRef& kv : result)
			out.append((const char*)kv.value.begin(), kv.value.size());
	} catch (Error& e) {
		if (cancelled(e))
			throw;
		co_return false;
	}
	co_return true;
}
