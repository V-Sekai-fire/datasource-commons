/*
 * conformance.cpp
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

// Runs a smoke guest on FlowRV with the Linux-syscall bridge alone and a seeded driver. The guest writes
// "NBODY <hex>" (seed-independent) and "IODIGEST <hex>" (folds the driver's clock and entropy) to fd 1.
// NBODY must be the cross-host golden value for two seeds, and a seed run twice must repeat IODIGEST.
#include "flowrv/FlowRV.h"
#include "flowrv/IIoDriver.h"

#include <cstdint>
#include <cstdio>
#include <fstream>
#include <iterator>
#include <optional>
#include <string>
#include <vector>

namespace {

// The cross-host golden N-body digest the simulation gate asserts (NetphysCompute.cpp NBODY_GOLDEN).
const uint64_t NBODY_GOLDEN = 0x5c0ac9fc593e5a9bULL;
const uint64_t INSTRUCTION_BUDGET = 4000000000ULL;

// A clock that advances a fixed step per read and an xorshift entropy stream off the seed.
struct SeededDriver : netphys::IIoDriver {
	uint64_t clockUs = 0;
	uint64_t state;
	explicit SeededDriver(uint64_t p_seed) : state(p_seed != 0 ? p_seed : 1) {}
	uint64_t now_us() override {
		clockUs += 1000;
		return clockUs;
	}
	void entropy_feed(const uint8_t*, size_t) override {}
	void random_fill(uint8_t* r_buffer, size_t p_count) override {
		for (size_t index = 0; index < p_count; index++) {
			state ^= state << 13;
			state ^= state >> 7;
			state ^= state << 17;
			r_buffer[index] = (uint8_t)state;
		}
	}
	size_t udp_poll(uint32_t*, uint16_t*, uint8_t*, size_t) override { return 0; }
	void udp_send(uint32_t, uint16_t, const uint8_t*, size_t) override {}
};

std::optional<uint64_t> digest(std::string const& p_stdout, std::string const& p_label) {
	std::string marker = p_label + " ";
	size_t at = p_stdout.find(marker);
	if (at == std::string::npos) {
		return std::nullopt;
	}
	return std::stoull(p_stdout.substr(at + marker.size()), nullptr, 16);
}

struct Run {
	bool exited = false;
	std::optional<uint64_t> nbody;
	std::optional<uint64_t> ioDigest;
};

Run runGuest(std::vector<uint8_t> const& p_elf, uint64_t p_seed) {
	Run result;
	netphys::FlowRV machine;
	if (!machine.loadElf(p_elf)) {
		return result;
	}
	SeededDriver driver(p_seed);
	result.exited = machine.run(driver, INSTRUCTION_BUDGET) && machine.exitCode == 0;
	result.nbody = digest(machine.capturedStdout, "NBODY");
	result.ioDigest = digest(machine.capturedStdout, "IODIGEST");
	return result;
}

} // namespace

int main(int p_argumentCount, char** p_arguments) {
	if (p_argumentCount != 2) {
		std::fprintf(stderr, "usage: conformance <guest.elf>\n");
		return 2;
	}
	std::ifstream file(p_arguments[1], std::ios::binary);
	std::vector<uint8_t> elf((std::istreambuf_iterator<char>(file)), std::istreambuf_iterator<char>());
	Run first = runGuest(elf, 1);
	Run again = runGuest(elf, 1);
	Run otherSeed = runGuest(elf, 2);
	bool exited = first.exited && again.exited && otherSeed.exited;
	bool golden = first.nbody == NBODY_GOLDEN && otherSeed.nbody == NBODY_GOLDEN;
	bool repeated = first.ioDigest.has_value() && first.ioDigest == again.ioDigest && first.nbody == again.nbody;
	std::printf("%s the guest exits 0 on the syscall bridge, three runs\n", exited ? "ok  " : "FAIL");
	std::printf("%s NBODY is the golden %016llx for seeds 1 and 2 (got %016llx)\n",
	            golden ? "ok  " : "FAIL",
	            (unsigned long long)NBODY_GOLDEN,
	            (unsigned long long)first.nbody.value_or(0));
	std::printf("%s seed 1 run twice repeats IODIGEST %016llx\n",
	            repeated ? "ok  " : "FAIL",
	            (unsigned long long)first.ioDigest.value_or(0));
	bool passed = exited && golden && repeated;
	std::printf("%s\n", passed ? "conformance: PASS" : "conformance: FAIL");
	return passed ? 0 : 1;
}
