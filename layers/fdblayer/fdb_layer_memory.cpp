/*
 * fdb_layer_memory.cpp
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

// The world kept in memory only: every transaction is accepted and nothing is written. The default until the
// Flow FoundationDB layer is switched on (--fdb), so the game can run and be tested before the layer exists.
#include "fdb_layer.hpp"

std::string tuple_key(const char* kind, int64_t id) {
	std::string key(kind);
	if (id >= 0) {
		key += '/';
		key += std::to_string(id);
	}
	return key;
}

void BlockTxn::set_block(uint32_t, std::string) {}
void BlockTxn::clear_blocks_from(uint32_t) {}
void BlockTxn::clear_block_range(uint32_t, uint32_t) {}
void BlockTxn::set_bar(int, uint32_t) {}
void BlockTxn::guard_cells(int, uint32_t, uint32_t) {}
void BlockTxn::set_prow(uint32_t, const uint8_t*) {}
void BlockTxn::clear_prow(uint32_t) {}
void BlockTxn::set_name(uint32_t, const std::string&) {}
void BlockTxn::clear_name(uint32_t) {}
void BlockTxn::set_tick(const uint8_t*, size_t) {}

bool FdbLayer::open(const std::string&, int) {
	return true;
}
bool FdbLayer::reset() {
	return true;
}
FdbLayer::Warm FdbLayer::warm(double, double, int, double) {
	return { 0.0, 0.0, 0, true };
}
int64_t FdbLayer::read_version() {
	return 0;
}
uint32_t FdbLayer::read_bar_min(const char*, int) {
	return UINT32_MAX;
}
void FdbLayer::set_read_bar(int, uint32_t) {}
bool FdbLayer::commit_prows(int, uint32_t, const std::vector<std::pair<uint32_t, const uint8_t*>>&, const std::vector<uint32_t>&) {
	return true;
}
void FdbLayer::mark_ready() {}
bool FdbLayer::wait_ready(double) {
	return true;
}
void FdbLayer::start(BlockTxn&, int64_t) {}
bool FdbLayer::finish(BlockTxn&) {
	return true;
}
bool FdbLayer::timed_wait(struct FDB_future*) {
	return true;
}
bool FdbLayer::read_block(uint32_t, std::string&) {
	return false;
}
bool FdbLayer::read_world(std::string&) {
	return false;
}
bool FdbLayer::read_prows(std::string&) {
	return false;
}
