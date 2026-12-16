/*
 * StoreRelations.h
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

// The relations the logic store owns. Only this header builds their keys. All are FDB string tuples
// (StoreTuple.h) except the guest rows, which keep the raw flowrv/ prefix the guests already use:
//   ("edb",  relation, subject, object)          -> ""              a binary fact, enumerable by subject
//   ("edbr", relation, object, subject)          -> ""              its reverse index, enumerable by object
//   ("rule", headPredicate, id)                  -> serialized rule the language owns the rule format
//   ("asset", name, sha256, chunkIndex as u64be) -> chunk bytes     a content-addressed blob
//   "flowrv/" + guest key bytes                  -> guest bytes     a FlowRV guest's own rows
// Readers are coroutines over the NetphysTxn concept. Writers need only its set(key, value), so a bare
// client transaction with that one method writes the same rows.
#ifndef FDBSERVER_NETPHYS_STORERELATIONS_H
#define FDBSERVER_NETPHYS_STORERELATIONS_H
#pragma once

#include "logicstore/INetphysTxn.h"
#include "logicstore/StoreTuple.h"

#include <coroutine>
#include <cstdint>
#include <optional>
#include <utility>
#include <vector>

namespace netphys {
namespace store {

inline constexpr int RULE_READ_LIMIT = 1000;
inline constexpr int FACT_READ_LIMIT = 10000;
inline constexpr int ASSET_READ_BATCH = 10000;

inline ByteString factKey(ByteView p_relation, ByteView p_subject, ByteView p_object) {
	return encodeTuple({ ByteView("edb"), p_relation, p_subject, p_object });
}

inline ByteString reverseFactKey(ByteView p_relation, ByteView p_subject, ByteView p_object) {
	return encodeTuple({ ByteView("edbr"), p_relation, p_object, p_subject });
}

inline ByteString ruleKey(ByteView p_headPredicate, ByteView p_id) {
	return encodeTuple({ ByteView("rule"), p_headPredicate, p_id });
}

inline ByteString prefixedKey(ByteView p_prefix, ByteView p_bytes) {
	ByteString key(p_prefix);
	key.append(p_bytes);
	return key;
}

// A guest names its keys as raw bytes; they stay under one prefix, so a guest never writes another
// relation's rows.
inline ByteString guestRowKey(ByteView p_guestKey) {
	return prefixedKey("flowrv/", p_guestKey);
}

// The big-endian index makes key order chunk order, so one range read folds the blob.
inline ByteString assetChunkKey(ByteView p_name, ByteView p_sha256, uint64_t p_chunkIndex) {
	ByteString indexBigEndian(8, '\0');
	for (int byteIndex = 0; byteIndex < 8; byteIndex++) {
		indexBigEndian[byteIndex] = (char)(p_chunkIndex >> (56 - 8 * byteIndex));
	}
	return encodeTuple({ ByteView("asset"), p_name, p_sha256, indexBigEndian });
}

// A fact is always written with its reverse index.
template <class Txn>
void writeFact(Txn& p_transaction, ByteView p_relation, ByteView p_subject, ByteView p_object) {
	p_transaction.set(factKey(p_relation, p_subject, p_object), ByteView());
	p_transaction.set(reverseFactKey(p_relation, p_subject, p_object), ByteView());
}

template <class Txn>
void writeRule(Txn& p_transaction, ByteView p_headPredicate, ByteView p_id, ByteView p_serializedRule) {
	p_transaction.set(ruleKey(p_headPredicate, p_id), p_serializedRule);
}

// The serialized rules for p_headPredicate, in id order.
template <class Txn>
typename Txn::template Result<std::vector<ByteString>> readRules(Txn& p_transaction, ByteView p_headPredicate) {
	ByteString prefix = encodeTuple({ ByteView("rule"), p_headPredicate });
	RangeResult rows = co_await p_transaction.getRange(prefix, strinc(prefix), RULE_READ_LIMIT);
	std::vector<ByteString> rules;
	rules.reserve(rows.size());
	for (KeyValue& row : rows) {
		rules.push_back(std::move(row.value));
	}
	co_return rules;
}

template <class Txn>
typename Txn::template Result<bool> factExists(Txn& p_transaction,
                                               ByteView p_relation,
                                               ByteView p_subject,
                                               ByteView p_object) {
	std::optional<ByteString> row = co_await p_transaction.get(factKey(p_relation, p_subject, p_object));
	co_return row.has_value();
}

// The objects of p_subject's p_relation facts, in key order.
template <class Txn>
typename Txn::template Result<std::vector<ByteString>> readObjects(Txn& p_transaction,
                                                                   ByteView p_relation,
                                                                   ByteView p_subject) {
	ByteString prefix = encodeTuple({ ByteView("edb"), p_relation, p_subject });
	RangeResult rows = co_await p_transaction.getRange(prefix, strinc(prefix), FACT_READ_LIMIT);
	std::vector<ByteString> objects;
	objects.reserve(rows.size());
	for (KeyValue const& row : rows) {
		objects.push_back(decodeTrailingElement(row.key, prefix));
	}
	co_return objects;
}

// The subjects of the p_relation facts about p_object, in key order.
template <class Txn>
typename Txn::template Result<std::vector<ByteString>> readSubjects(Txn& p_transaction,
                                                                    ByteView p_relation,
                                                                    ByteView p_object) {
	ByteString prefix = encodeTuple({ ByteView("edbr"), p_relation, p_object });
	RangeResult rows = co_await p_transaction.getRange(prefix, strinc(prefix), FACT_READ_LIMIT);
	std::vector<ByteString> subjects;
	subjects.reserve(rows.size());
	for (KeyValue const& row : rows) {
		subjects.push_back(decodeTrailingElement(row.key, prefix));
	}
	co_return subjects;
}

// Concatenate, in key order, the values of every row under the tuple prefix p_prefixElements.
template <class Txn>
typename Txn::template Result<Unit> foldChunks(Txn& p_transaction,
                                               std::vector<ByteView> p_prefixElements,
                                               std::vector<uint8_t>& r_bytes) {
	ByteString prefix = encodeTuple(p_prefixElements);
	ByteString end = strinc(prefix);
	ByteString cursor = prefix;
	for (;;) {
		RangeResult chunks = co_await p_transaction.getRange(cursor, end, ASSET_READ_BATCH);
		if (chunks.empty()) {
			break;
		}
		for (KeyValue const& chunk : chunks) {
			r_bytes.insert(r_bytes.end(), chunk.value.begin(), chunk.value.end());
		}
		// A blob can outgrow one batch: continue just past the last key read.
		cursor = chunks.back().key;
		cursor.push_back('\x00');
	}
	co_return Unit{};
}

template <class Txn>
typename Txn::template Result<Unit> readAsset(Txn& p_transaction,
                                              ByteView p_name,
                                              ByteView p_sha256,
                                              std::vector<uint8_t>& r_bytes) {
	co_await foldChunks(p_transaction, { ByteView("asset"), p_name, p_sha256 }, r_bytes);
	co_return Unit{};
}

} // namespace store
} // namespace netphys

#endif // FDBSERVER_NETPHYS_STORERELATIONS_H
