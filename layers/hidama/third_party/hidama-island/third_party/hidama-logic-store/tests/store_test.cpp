/*
 * store_test.cpp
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

// The store's keys and point reads over MemTxn. The expected bytes are the FDB tuple layer's string
// encoding (0x02, the bytes with 0x00 escaped as 0x00 0xff, 0x00), not a first run's output.
#include "logicstore/MemTxn.h"
#include "logicstore/Sha256.h"
#include "logicstore/StoreRelations.h"

#include <cstdint>
#include <cstdio>
#include <map>
#include <string>

namespace {

int failures = 0;

void expect(bool p_holds, const char* p_what) {
	std::printf("%s %s\n", p_holds ? "ok  " : "FAIL", p_what);
	failures += p_holds ? 0 : 1;
}

std::string bytes(const char* p_text, size_t p_count) {
	return std::string(p_text, p_count);
}

} // namespace

int main() {
	using netphys::ByteString;
	namespace store = netphys::store;

	expect(store::encodeTuple({ "edb", bytes("a\0b", 3) }) == bytes("\x02"
	                                                                "edb\x00\x02"
	                                                                "a\x00\xff"
	                                                                "b\x00",
	                                                                11),
	       "encodeTuple writes 0x02, the escaped bytes and 0x00 per element");
	expect(store::strinc(bytes("ab\xff", 3)) == "ac", "strinc drops trailing 0xff bytes and increments the last byte");
	ByteString prefix = store::encodeTuple({ "edb", "member", "alice" });
	ByteString key = store::encodeTuple({ "edb", "member", "alice", bytes("ad\0mins", 7) });
	expect(store::decodeTrailingElement(key, prefix) == bytes("ad\0mins", 7),
	       "decodeTrailingElement reverses the escape");
	expect(store::factKey("member", "alice", "admins") == store::encodeTuple({ "edb", "member", "alice", "admins" }),
	       "factKey is the (edb, relation, subject, object) tuple");
	expect(store::reverseFactKey("member", "alice", "admins") ==
	           store::encodeTuple({ "edbr", "member", "admins", "alice" }),
	       "reverseFactKey swaps subject and object under edbr");
	expect(store::assetChunkKey("guest", "sha", 1) < store::assetChunkKey("guest", "sha", 256),
	       "asset chunk keys sort in chunk order");
	expect(store::guestRowKey("k") == "flowrv/k", "a guest's rows stay under flowrv/");

	std::map<std::string, std::string> rows;
	MemTxn writer(&rows);
	store::writeFact(writer, "member", "alice", "admins");
	store::writeRule(writer, "member", "0", "rule bytes");
	writer.commit().get();
	expect(rows.size() == 3, "writeFact writes the fact and its reverse index, writeRule one row");
	expect(rows.count(store::reverseFactKey("member", "alice", "admins")) == 1, "the reverse index row is there");
	MemTxn reader(&rows);
	expect(store::factExists(reader, "member", "alice", "admins").get(), "factExists finds a written fact");
	expect(!store::factExists(reader, "member", "admins", "alice").get(), "factExists does not read the reverse index");

	netphys::Sha256 hash;
	hash.update((const uint8_t*)"abc", 3);
	uint8_t digest[32];
	hash.finish(digest);
	expect(digest[0] == 0xba && digest[1] == 0x78 && digest[31] == 0xad, "Sha256 of abc is the FIPS 180-2 vector");

	std::printf("%s\n", failures == 0 ? "store_test: PASS" : "store_test: FAIL");
	return failures == 0 ? 0 : 1;
}
