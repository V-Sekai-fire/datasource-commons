/*
 * guestrv_flowrv.cpp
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

// Runs a GuestRV case file through FlowRV's step() (fdbserver/netphys/FlowRV.h), the interpreter GuestRV replaces,
// and prints "guestrv state <fnv1a>" and "guestrv mem <fnv1a>" in GuestRV's layout. A hart stops at ECALL (status 1,
// cause 8), at HALT (status 2; FlowRV keeps no cause, so 2 is written) or at its budget. FlowRV is not the reference
// (the RISC-V spec is): it tolerates reserved encodings, so it is compared only on `loops` cases, which have none.
//
//   guestrv_flowrv <cases.bin> [dump-dir]
#include "fdbserver/netphys/FlowRV.h"

#include <cstdio>
#include <fstream>
#include <iterator>
#include <string>
#include <vector>

extern "C" {
#include "common.h"
#include "guestrv_cases.h"
}

int main(int argc, char** argv) {
	if (argc < 2) {
		std::fprintf(stderr, "usage: guestrv_flowrv <cases.bin> [dump-dir]\n");
		return 2;
	}
	std::ifstream input(argv[1], std::ios::binary);
	std::vector<uint8_t> bytes((std::istreambuf_iterator<char>(input)), std::istreambuf_iterator<char>());
	uint64_t header[3];
	std::memcpy(header, bytes.data(), sizeof header);
	if (bytes.size() < sizeof header || header[0] != GUESTRV_MAGIC) {
		std::fprintf(stderr, "%s is not a GuestRV case file\n", argv[1]);
		return 2;
	}
	uint64_t harts = header[1], memWords = header[2];
	uint64_t* state = reinterpret_cast<uint64_t*>(bytes.data() + GUESTRV_HEADER_BYTES);
	uint32_t* mem = reinterpret_cast<uint32_t*>(state + harts * GUESTRV_STATE_WORDS);
	for (uint64_t hart = 0; hart < harts; hart++) {
		uint64_t* record = state + hart * GUESTRV_STATE_WORDS;
		uint32_t* window = mem + record[GUESTRV_MEM_BASE];
		netphys::FlowRV machine;
		machine.memBase = record[GUESTRV_GUEST_BASE];
		machine.mem.assign(record[GUESTRV_MEM_BYTES], 0);
		std::memcpy(machine.mem.data(), window, record[GUESTRV_MEM_BYTES]);
		for (int reg = 0; reg < 32; reg++) {
			machine.x[reg] = static_cast<int64_t>(record[reg]);
		}
		machine.pc = record[GUESTRV_PC];
		uint64_t status = record[GUESTRV_STATUS];
		while (status == 0 && machine.instrs < record[GUESTRV_BUDGET]) {
			netphys::FlowRV::StepR result = machine.step();
			if (result == netphys::FlowRV::ECALL) {
				status = 1;
				record[GUESTRV_CAUSE] = 8;
			} else if (result == netphys::FlowRV::HALT) {
				status = 2;
				record[GUESTRV_CAUSE] = 2;
			}
		}
		for (int reg = 0; reg < 32; reg++) {
			record[reg] = static_cast<uint64_t>(machine.x[reg]);
		}
		record[GUESTRV_PC] = machine.pc;
		record[GUESTRV_STATUS] = status;
		record[GUESTRV_COUNT] = machine.instrs;
		std::memcpy(window, machine.mem.data(), record[GUESTRV_MEM_BYTES]);
	}
	std::printf(
	    "guestrv state %016llx\n",
	    (unsigned long long)fnv1a(reinterpret_cast<uint32_t*>(state), (uint32_t)(harts * GUESTRV_STATE_WORDS * 2)));
	std::printf("guestrv mem %016llx\n", (unsigned long long)fnv1a(mem, (uint32_t)(harts * memWords)));
	if (argc > 2) {
		std::string directory = argv[2];
		std::FILE* output = std::fopen((directory + "/state.bin").c_str(), "wb");
		std::fwrite(state, 8, harts * GUESTRV_STATE_WORDS, output);
		std::fclose(output);
		output = std::fopen((directory + "/mem.bin").c_str(), "wb");
		std::fwrite(mem, 4, harts * memWords, output);
		std::fclose(output);
	}
	return 0;
}
