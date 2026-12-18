/*
 * NetphysFlowTxn.h
 *
 * Copyright 2026 K. S. Ernest (iFire) Lee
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

// The gate's seam A: a Flow Transaction as the NetphysTxn concept, so the carved netphys code runs in the
// simulator. It names Transaction, Future and Error, so it stays out of libnetphys.
#ifndef FDBSERVER_WORKLOADS_NETPHYSFLOWTXN_H
#define FDBSERVER_WORKLOADS_NETPHYSFLOWTXN_H
#pragma once

#include "fdbclient/NativeAPI.h"
#include "logicstore/INetphysTxn.h"
#include "island/NetphysReferee.h"
#include "flow/flow.h"

#include <cstdint>
#include <optional>

namespace netphys {
namespace gate {

inline StringRef toStringRef(ByteView p_bytes) {
	return StringRef((const uint8_t*)p_bytes.data(), p_bytes.size());
}

inline ByteString toByteString(StringRef p_bytes) {
	return ByteString((const char*)p_bytes.begin(), p_bytes.size());
}

// Every method lets Flow's Error through unchanged. A Flow coroutine turns any other exception into
// unknown_error (flow/CoroutinesImpl.h), so a TxnError thrown here would reach no carved catch and would
// fail the simulation; a caller that needs the referee's outcome maps the Error itself.
struct FlowTxnAdapter {
	Transaction* transaction = nullptr;

	template <class T>
	using Result = Future<T>;

	Future<std::optional<ByteString>> get(ByteView p_key) {
		Key copied = Key(toStringRef(p_key));
		Optional<Value> value = co_await transaction->get(copied);
		if (value.present()) {
			co_return std::optional<ByteString>(toByteString(value.get()));
		}
		co_return std::optional<ByteString>();
	}

	Future<netphys::RangeResult> getRange(ByteView p_beginKey, ByteView p_endKey, int p_limit) {
		Key beginCopied = Key(toStringRef(p_beginKey));
		Key endCopied = Key(toStringRef(p_endKey));
		::RangeResult rows = co_await transaction->getRange(KeyRangeRef(beginCopied, endCopied), p_limit);
		netphys::RangeResult out;
		out.reserve(rows.size());
		for (KeyValueRef const& row : rows) {
			out.push_back(netphys::KeyValue{ toByteString(row.key), toByteString(row.value) });
		}
		co_return out;
	}

	void set(ByteView p_key, ByteView p_value) {
		transaction->set(Key(toStringRef(p_key)), Value(toStringRef(p_value)));
	}
	void clear(ByteView p_key) { transaction->clear(Key(toStringRef(p_key))); }

	Future<Unit> commit() {
		co_await transaction->commit();
		co_return Unit{};
	}

	Future<Unit> onError(int p_code) {
		co_await transaction->onError(Error::fromCode(p_code));
		co_return Unit{};
	}

	void reset() { transaction->reset(); }
};

// rebacApply on a fresh transaction, with Flow's Error mapped as the carved catch maps a TxnError:
// not_committed (1020) is the observed CONFLICT and any other error OUT_ERR. Cancellation propagates.
inline Future<int> rebacApplyInTransaction(Database p_database,
                                           uint32_t p_zone,
                                           uint32_t p_gid,
                                           uint32_t p_player,
                                           int p_action) {
	Transaction transaction(p_database);
	FlowTxnAdapter adapter{ &transaction };
	try {
		int outcome = co_await rebacApply(adapter, p_zone, p_gid, p_player, p_action);
		co_return outcome;
	} catch (Error& error) {
		if (error.code() == error_code_actor_cancelled) {
			throw;
		}
		co_return error.code() == error_code_not_committed ? OUT_CONFLICT : OUT_ERR;
	}
}

} // namespace gate
} // namespace netphys

#endif // FDBSERVER_WORKLOADS_NETPHYSFLOWTXN_H
