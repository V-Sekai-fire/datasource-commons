/*
 * guestrv_cases.c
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

/*
 * Writes a GuestRV case file of seeded random rv64i programs, one per hart.
 *
 *   guestrv_cases <out.bin> <seed> <harts> <budget> [spec|loops|program=<code.bin>]
 *
 * Each hart has 16 KiB at guestBase 0x80010000: 2 KiB of code, then zero, then a data region that loads and stores
 * reach through x31 (never written); x30 holds the code base for JALR. `spec`, the default, is for the judge
 * (sail-riscv and Spike): control flow only forward, so every hart ends in a trap, and the mix includes what must trap:
 * reserved encodings, misaligned jump targets, accesses outside the window, EBREAK and random words. `loops` is legal
 * code with backward branches that runs to its budget, for long runs on the GPUs and for FlowRV. `program=` puts the
 * same raw code in every hart, with random registers and data.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "guestrv_cases.h"

#define MEM_WORDS 4096u
#define CODE_INSTRUCTIONS 512u
#define GUEST_BASE 0x80010000ull

static uint64_t randomState;
static uint64_t nextRandom(void) {
	randomState ^= randomState << 13;
	randomState ^= randomState >> 7;
	randomState ^= randomState << 17;
	return randomState;
}
static uint32_t below(uint32_t limit) {
	return (uint32_t)(nextRandom() % limit);
}

static uint32_t encodeR(uint32_t funct7, uint32_t rs2, uint32_t rs1, uint32_t funct3, uint32_t rd, uint32_t opcode) {
	return funct7 << 25 | rs2 << 20 | rs1 << 15 | funct3 << 12 | rd << 7 | opcode;
}
static uint32_t encodeI(int32_t immediate, uint32_t rs1, uint32_t funct3, uint32_t rd, uint32_t opcode) {
	return ((uint32_t)immediate & 0xfff) << 20 | rs1 << 15 | funct3 << 12 | rd << 7 | opcode;
}
static uint32_t encodeS(int32_t immediate, uint32_t rs2, uint32_t rs1, uint32_t funct3) {
	uint32_t bits = (uint32_t)immediate;
	return (bits >> 5 & 0x7f) << 25 | rs2 << 20 | rs1 << 15 | funct3 << 12 | (bits & 0x1f) << 7 | 0x23;
}
static uint32_t encodeB(int32_t offset, uint32_t rs2, uint32_t rs1, uint32_t funct3) {
	uint32_t bits = (uint32_t)offset;
	return (bits >> 12 & 1) << 31 | (bits >> 5 & 0x3f) << 25 | rs2 << 20 | rs1 << 15 | funct3 << 12 |
	       (bits >> 1 & 0xf) << 8 | (bits >> 11 & 1) << 7 | 0x63;
}
static uint32_t encodeJ(int32_t offset, uint32_t rd) {
	uint32_t bits = (uint32_t)offset;
	return (bits >> 20 & 1) << 31 | (bits >> 1 & 0x3ff) << 21 | (bits >> 11 & 1) << 20 | (bits >> 12 & 0xff) << 12 |
	       rd << 7 | 0x6f;
}

static uint64_t interestingValue(void) {
	static const uint64_t edges[] = { 0,
		                              1,
		                              2,
		                              0x7fffffffull,
		                              0x80000000ull,
		                              0xffffffffull,
		                              0x7fffffffffffffffull,
		                              0x8000000000000000ull,
		                              0xffffffffffffffffull,
		                              0xfffffffffffff800ull };
	switch (below(4)) {
	case 0:
		return edges[below(sizeof edges / sizeof edges[0])];
	case 1:
		return below(4096);
	default:
		return nextRandom();
	}
}

static uint32_t randomRegister(void) {
	return below(30);
}

static int spec = 1;
/* Odd harts keep data accesses naturally aligned, so Spike, which traps misaligned ones, can judge them too. */
static int alignedData;

static int32_t dataOffset(uint32_t width) {
	int32_t offset = (int32_t)below(4096) - 2048;
	return alignedData ? offset & ~(int32_t)(width - 1) : offset;
}

/* A short forward hop under `spec`, so programs end at a trap after running most of their code; anywhere otherwise. */
static uint32_t targetIndex(uint32_t index) {
	if (!spec) {
		return below(CODE_INSTRUCTIONS);
	}
	uint32_t remaining = CODE_INSTRUCTIONS - 1 - index;
	return index + 1 + below(remaining < 8 ? remaining : 8);
}

/* Under `spec` one target in 16 is off by two bytes, which must trap as misaligned. */
static int32_t codeOffset(uint32_t index) {
	int32_t offset = ((int32_t)targetIndex(index) - (int32_t)index) * 4;
	return spec && below(32) == 0 ? offset + 2 : offset;
}

static uint32_t memoryBase(uint32_t rs1) {
	return spec && below(64) == 0 ? rs1 : 31;
}

/* Encodings an rv64i hart must refuse: reserved shift forms, funct3 and funct7 values, and other extensions. */
static uint32_t reservedInstruction(uint32_t rd, uint32_t rs1, uint32_t rs2) {
	switch (below(10)) {
	case 0:
		return encodeI((int32_t)((1u + below(63)) << 6 | below(64)), rs1, 1, rd, 0x13); /* SLLI with imm[11:6] != 0 */
	case 1:
		return encodeI((int32_t)((1u + below(31)) << 5 | below(32)), rs1, 5, rd, 0x1b); /* SRLIW/SRAIW, bad imm[11:5] */
	case 2:
		return encodeI((int32_t)(nextRandom() & 0xfff), rs1, 2 + below(2) + 2 * below(2), rd, 0x1b);
	case 3:
		return encodeR(1, rs2, rs1, below(8), rd, 0x33 | (below(2) << 3)); /* M and M-word */
	case 4:
		return encodeR(0x20, rs2, rs1, 1 + below(4), rd, 0x33); /* funct7 0x20 with funct3 1..4 */
	case 5:
		return encodeI((int32_t)(nextRandom() & 0xfff), rs1, 7, rd, 0x03); /* load funct3 7 */
	case 6:
		return encodeS((int32_t)(nextRandom() & 0xfff), rs2, rs1, 4 + below(4)); /* store funct3 4..7 */
	case 7:
		return encodeI((int32_t)(nextRandom() & 0xfff), rs1, 1 + below(7), rd, 0x67); /* JALR funct3 != 0 */
	case 8:
		return 0x00001073u | (uint32_t)(nextRandom() & 0xfff00000u) | below(3) << 12 | rd << 7; /* CSR access */
	default:
		return (uint32_t)nextRandom();
	}
}

static uint32_t randomInstruction(uint32_t index) {
	uint32_t rd = randomRegister(), rs1 = randomRegister(), rs2 = randomRegister();
	if (spec && below(96) == 0) {
		return reservedInstruction(rd, rs1, rs2);
	}
	switch (below(20)) {
	case 0:
		return (uint32_t)(nextRandom() & 0xfffff000u) | rd << 7 | 0x37;
	case 1:
		return (uint32_t)(nextRandom() & 0xfffff000u) | rd << 7 | 0x17;
	case 2:
	case 3: {
		uint32_t funct3 = below(8);
		if (funct3 == 1) {
			return encodeI((int32_t)below(64), rs1, 1, rd, 0x13);
		}
		if (funct3 == 5) {
			return encodeI((int32_t)(below(64) | (below(2) << 10)), rs1, 5, rd, 0x13);
		}
		return encodeI((int32_t)(nextRandom() & 0xfff), rs1, funct3, rd, 0x13);
	}
	case 4: {
		uint32_t choice = below(3);
		if (choice == 0) {
			return encodeI((int32_t)(nextRandom() & 0xfff), rs1, 0, rd, 0x1b);
		}
		if (choice == 1) {
			return encodeI((int32_t)below(32), rs1, 1, rd, 0x1b);
		}
		return encodeI((int32_t)(below(32) | (below(2) << 10)), rs1, 5, rd, 0x1b);
	}
	case 5:
	case 6: {
		uint32_t funct3 = below(8);
		uint32_t funct7 = (funct3 == 0 || funct3 == 5) && below(2) ? 0x20 : 0;
		return encodeR(funct7, rs2, rs1, funct3, rd, 0x33);
	}
	case 7: {
		static const uint32_t functions[] = { 0, 1, 5 };
		uint32_t funct3 = functions[below(3)];
		uint32_t funct7 = funct3 != 1 && below(2) ? 0x20 : 0;
		return encodeR(funct7, rs2, rs1, funct3, rd, 0x3b);
	}
	case 8:
	case 9:
	case 10: {
		uint32_t funct3 = below(7);
		return encodeI(dataOffset(1u << (funct3 & 3)), memoryBase(rs1), funct3, rd, 0x03);
	}
	case 11:
	case 12:
	case 13: {
		uint32_t funct3 = below(4);
		return encodeS(dataOffset(1u << funct3), rs2, memoryBase(rs1), funct3);
	}
	case 14:
	case 15: {
		static const uint32_t functions[] = { 0, 1, 4, 5, 6, 7 };
		return encodeB(codeOffset(index), rs2, rs1, functions[below(6)]);
	}
	case 16:
		return encodeJ(codeOffset(index), rd);
	case 17: {
		int32_t target = (int32_t)targetIndex(index) * 4 + (int32_t)below(2);
		return encodeI(spec && below(32) == 0 ? target + 2 : target, 30, 0, rd, 0x67);
	}
	case 18: {
		static const uint32_t fences[] = { 0x0ff0000fu, 0x8330000fu, 0x0000100fu, 0x0100000fu };
		if (spec && below(16) == 0) {
			return below(2) ? 0x00000073u : 0x00100073u; /* ECALL, EBREAK */
		}
		return fences[below(4)];
	}
	default:
		return encodeR(0, rs2, rs1, below(8), rd, 0x33);
	}
}

int main(int argc, char** argv) {
	if (argc < 5) {
		fprintf(stderr, "usage: guestrv_cases <out.bin> <seed> <harts> <budget> [spec|loops|program=<code.bin>]\n");
		return 2;
	}
	randomState = strtoull(argv[2], NULL, 0) * 0x9E3779B97F4A7C15ull + 1;
	uint64_t harts = strtoull(argv[3], NULL, 0);
	uint64_t budget = strtoull(argv[4], NULL, 0);
	spec = !(argc > 5 && (strcmp(argv[5], "loops") == 0 || strncmp(argv[5], "program=", 8) == 0));
	uint32_t program[CODE_INSTRUCTIONS] = { 0 };
	long programWords = -1;
	if (argc > 5 && strncmp(argv[5], "program=", 8) == 0) {
		FILE* code = fopen(argv[5] + 8, "rb");
		programWords = code ? (long)fread(program, 4, CODE_INSTRUCTIONS, code) : -1;
		if (programWords <= 0) {
			fprintf(stderr, "cannot read %s\n", argv[5] + 8);
			return 2;
		}
		fclose(code);
	}
	uint64_t guestBase = GUEST_BASE;
	uint64_t* state = calloc(harts * GUESTRV_STATE_WORDS, 8);
	uint32_t* mem = calloc(harts * MEM_WORDS, 4);
	for (uint64_t hart = 0; hart < harts; hart++) {
		uint64_t* record = state + hart * GUESTRV_STATE_WORDS;
		uint32_t* window = mem + hart * MEM_WORDS;
		alignedData = (int)(hart & 1);
		for (uint32_t reg = 1; reg < 30; reg++) {
			record[reg] = interestingValue();
		}
		record[30] = guestBase;
		record[31] = guestBase + 12288u;
		record[GUESTRV_PC] = guestBase;
		record[GUESTRV_BUDGET] = budget;
		record[GUESTRV_GUEST_BASE] = guestBase;
		record[GUESTRV_MEM_BYTES] = MEM_WORDS * 4;
		record[GUESTRV_MEM_BASE] = hart * MEM_WORDS;
		if (programWords > 0) {
			memcpy(window, program, sizeof program);
		} else {
			for (uint32_t index = 0; index < CODE_INSTRUCTIONS - 1; index++) {
				window[index] = randomInstruction(index);
			}
			window[CODE_INSTRUCTIONS - 1] = 0x00000073u;
		}
		for (uint32_t index = 2048; index < MEM_WORDS; index++) {
			window[index] = (uint32_t)nextRandom();
		}
	}
	FILE* output = fopen(argv[1], "wb");
	uint64_t header[3] = { GUESTRV_MAGIC, harts, MEM_WORDS };
	if (!output || fwrite(header, 8, 3, output) != 3 ||
	    fwrite(state, 8, harts * GUESTRV_STATE_WORDS, output) != harts * GUESTRV_STATE_WORDS ||
	    fwrite(mem, 4, harts * MEM_WORDS, output) != harts * MEM_WORDS) {
		fprintf(stderr, "cannot write %s\n", argv[1]);
		return 2;
	}
	fclose(output);
	return 0;
}
