/*
 * store_range_test.cpp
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

// The store's range reads over MemTxn: getRange itself, then the relation readers built on it.
#include "logicstore/MemTxn.h"
#include "logicstore/StoreRelations.h"

#include <cstdint>
#include <cstdio>
#include <map>
#include <string>
#include <vector>

namespace {

int failures = 0;

void expect(bool p_holds, const char* p_what) {
	std::printf("%s %s\n", p_holds ? "ok  " : "FAIL", p_what);
	failures += p_holds ? 0 : 1;
}

} // namespace

int main() {
	using netphys::ByteString;
	namespace store = netphys::store;

	std::map<std::string, std::string> rows = { { "a", "1" }, { "b", "2" }, { "c", "3" }, { "d", "4" } };
	MemTxn transaction(&rows);
	transaction.set("bb", "own");
	transaction.clear("c");
	netphys::RangeResult range = transaction.getRange("b", "d", 10).get();
	expect(range.size() == 2 && range[0].key == "b" && range[1].key == "bb" && range[1].value == "own",
	       "getRange reads [begin, end) in key order with the attempt's own set and clear applied");
	expect(transaction.getRange("a", "z", 2).get().size() == 2, "getRange stops at the limit");

	std::map<std::string, std::string> facts;
	MemTxn writer(&facts);
	store::writeFact(writer, "member", "alice", "admins");
	store::writeFact(writer, "member", "alice", "staff");
	store::writeFact(writer, "member", "carol", "staff");
	store::writeRule(writer, "member", "1", "second");
	store::writeRule(writer, "member", "0", "first");
	ByteString blob(70000, 'x');
	blob[0] = 'a';
	blob[69999] = 'z';
	for (uint64_t chunkIndex = 0; chunkIndex * 1000 < blob.size(); chunkIndex++) {
		writer.set(store::assetChunkKey("guest", "sha", chunkIndex), blob.substr(chunkIndex * 1000, 1000));
	}
	writer.commit().get();

	MemTxn reader(&facts);
	expect(store::readObjects(reader, "member", "alice").get() == std::vector<ByteString>{ "admins", "staff" },
	       "readObjects lists a subject's objects in key order");
	expect(store::readSubjects(reader, "member", "staff").get() == std::vector<ByteString>{ "alice", "carol" },
	       "readSubjects lists an object's subjects through the reverse index");
	expect(store::readRules(reader, "member").get() == std::vector<ByteString>{ "first", "second" },
	       "readRules returns a head's rules in id order");
	std::vector<uint8_t> folded;
	store::readAsset(reader, "guest", "sha", folded).get();
	expect(folded.size() == blob.size() && folded.front() == 'a' && folded.back() == 'z',
	       "readAsset folds 70 chunks in chunk order");

	std::printf("%s\n", failures == 0 ? "store_range_test: PASS" : "store_range_test: FAIL");
	return failures == 0 ? 0 : 1;
}
