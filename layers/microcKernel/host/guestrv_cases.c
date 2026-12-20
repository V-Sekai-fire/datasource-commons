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
 *   guestrv_cases <out.bin> <seed> <harts> <budget> [spec|loops|program=<code.bin>|vector=<level>]
 *
 * Each hart has 16 KiB at guestBase 0x80010000: 2 KiB of code, then zero, then a data region that loads and stores
 * reach through x31 (never written); x30 holds the code base for JALR. `spec`, the default, is for the judge
 * (sail-riscv and Spike): control flow only forward, so every hart ends in a trap, and the mix includes what must trap:
 * reserved encodings, misaligned jump targets, accesses outside the window, EBREAK and random words. `loops` is legal
 * code with backward branches that runs to its budget, for long runs on the GPUs and for FlowRV. `program=` puts the
 * same raw code in every hart, with random registers and data. `vector=` is `spec` for one Zve64x level of the
 * frontier (config, load-store, arith, shift, compare, reduce, memory-modes): the seed picks the SEW and LMUL
 * situation, (seed - 1) mod 8 into e8 m1, e16 m2, e32 m4, e64 m8, e8 mf8, e16 mf4, e32 mf2, e64 m1, and draws the
 * program. No program writes a nonzero vstart: sail traps vector arithmetic on one, as the spec permits, where Spike
 * resumes.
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

/* x28, x30 and x31 are pointers the programs keep. */
static uint32_t randomRegister(void) {
	uint32_t reg = below(29);
	return reg == 28 ? 27 : reg;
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

/* The Zve64x levels. A level's programs are mostly its own instructions, with vsetvli in the situation and scalar
 * rv64i around them. */
enum {
	LEVEL_NONE = -1,
	LEVEL_CONFIG,
	LEVEL_LOAD_STORE,
	LEVEL_ARITH,
	LEVEL_SHIFT,
	LEVEL_COMPARE,
	LEVEL_REDUCE,
	LEVEL_MEMORY_MODES,
	LEVEL_MULTIPLY_DIVIDE,
	LEVEL_WIDEN_NARROW,
	LEVEL_FIXED_POINT,
	LEVEL_CARRY,
	LEVEL_MASK
};
static const char* const levelNames[] = { "config",       "load-store",  "arith",        "shift",
	                                      "compare",      "reduce",      "memory-modes", "multiply-divide",
	                                      "widen-narrow", "fixed-point", "carry",        "mask" };
static int vectorLevel = LEVEL_NONE;
static uint32_t situationSew, situationLmul;

static uint32_t lmulBiased(uint32_t vlmul) {
	return vlmul < 4 ? vlmul + 3 : vlmul - 5;
}
static uint32_t situationVlmax(void) {
	return 1u << (1 + lmulBiased(situationLmul) - situationSew);
}
static uint32_t situationGroup(void) {
	return situationLmul < 4 ? 1u << situationLmul : 1u;
}
/* The situation's vtype, with random tail and mask policies. */
static uint32_t situationVtype(void) {
	return below(4) << 6 | situationSew << 3 | situationLmul;
}
/* A register group base for the situation, misaligned one time in 128 so the alignment check is exercised; v0, the
 * mask, one time in 4 as often as the others, since a masked instruction may not read it as a source. */
static uint32_t groupRegister(uint32_t group) {
	uint32_t base = below(32) & ~(group - 1);
	if (base == 0 && below(4) != 0) {
		base = group + (below(32 - group) & ~(group - 1));
	}
	return below(128) == 0 ? below(32) : base;
}

static uint32_t encodeVector(uint32_t funct6, uint32_t vm, uint32_t vs2, uint32_t vs1, uint32_t funct3, uint32_t vd) {
	return funct6 << 26 | vm << 25 | vs2 << 20 | vs1 << 15 | funct3 << 12 | vd << 7 | 0x57;
}
static uint32_t encodeCsr(uint32_t csr, uint32_t rs1, uint32_t funct3, uint32_t rd) {
	return csr << 20 | rs1 << 15 | funct3 << 12 | rd << 7 | 0x73;
}

/* vsetvli or vsetivli in the situation; AVL from a register (which may hold anything) or a small immediate. */
static uint32_t situationConfigure(uint32_t rd) {
	if (below(2)) {
		return (below(32) & 0x1f) << 15 | 3u << 30 | situationVtype() << 20 | 7u << 12 | rd << 7 | 0x57;
	}
	return situationVtype() << 20 | randomRegister() << 15 | 7u << 12 | rd << 7 | 0x57;
}

static uint32_t randomVtype(void) {
	switch (below(4)) {
	case 0:
		return situationVtype();
	case 1:
		return (uint32_t)(nextRandom() & 0x7ff); /* reserved more often than not */
	default:
		return below(4) << 6 | below(4) << 3 | (below(7) + (below(2) ? 1 : 0)) % 8;
	}
}

/* Instructions to emit after the one returned, in order: vsetvl's vtype is set by an ADDI before it, and a memory
 * instruction's base, stride and index registers just before it. */
static uint32_t pendingQueue[4];
static uint32_t pendingCount, pendingNext;
static void queue(uint32_t instruction) {
	if (pendingCount < sizeof pendingQueue / sizeof pendingQueue[0]) {
		pendingQueue[pendingCount++] = instruction;
	}
}

static uint32_t configInstruction(uint32_t rd) {
	static const uint32_t readable[] = { 0x008, 0x009, 0x00a, 0x00f, 0xc20, 0xc21, 0xc22 };
	static const uint32_t writable[] = { 0x009, 0x00a, 0x00f };
	switch (below(8)) {
	case 0:
		return situationConfigure(rd);
	case 1: {
		uint32_t rs1 = below(4) == 0 ? 0 : randomRegister();
		return randomVtype() << 20 | rs1 << 15 | 7u << 12 | (below(4) == 0 ? 0 : rd) << 7 | 0x57;
	}
	case 2:
		return 3u << 30 | (randomVtype() & 0x3ff) << 20 | below(32) << 15 | 7u << 12 | rd << 7 | 0x57;
	case 3:
		queue(0x40u << 25 | 29u << 20 | (below(4) == 0 ? 0 : randomRegister()) << 15 | 7u << 12 | rd << 7 | 0x57);
		return encodeI((int32_t)randomVtype(), 0, 0, 29, 0x13);
	case 4:
		return encodeCsr(readable[below(7)], 0, 2, rd); /* csrr */
	case 5:
		return encodeCsr(writable[below(3)], randomRegister(), 1 + below(3), rd);
	case 6:
		return encodeCsr(writable[below(3)], below(32), 5 + below(3), rd);
	default:
		/* Writes that must trap (read-only CSRs), and a vstart write of zero. */
		return below(2) ? encodeCsr(0xc20 + below(3), 1 + below(29), 1 + below(3), rd) : encodeCsr(0x008, 0, 5, rd);
	}
}

static uint32_t memoryInstruction(void) {
	static const uint32_t widths[] = { 0, 5, 6, 7 };
	uint32_t eewCode = below(4);
	int32_t emul = (int32_t)lmulBiased(situationLmul) + (int32_t)eewCode - (int32_t)situationSew;
	uint32_t group = emul > 3 && emul <= 6 ? 1u << (emul - 3) : 1u;
	uint32_t vm = below(3) ? 1u : 0u;
	uint32_t vd = groupRegister(group);
	if (!vm && vd == 0 && below(8)) {
		vd = group;
	}
	/* x29 = x31 + an 8-byte-aligned offset; one in 16 lands near the window's end so the access faults part way. */
	int32_t offset = below(16) == 0 ? 4088 - 8 * (int32_t)below(16) : ((int32_t)below(3072) - 2048) & ~7;
	queue((below(2) ? 0x27u : 0x07u) | vd << 7 | widths[eewCode] << 12 | 29u << 15 | vm << 25);
	return encodeI(offset - (offset >= 2048 ? 2048 : 0), offset >= 2048 ? 28 : 31, 0, 29, 0x13);
}

/* x29 = x31 + an 8-byte-aligned offset, near the window's end one time in `nearEnd`. */
static uint32_t baseSetup(uint32_t nearEnd) {
	int32_t offset = below(nearEnd) == 0 ? 4088 - 8 * (int32_t)below(16) : ((int32_t)below(3072) - 2048) & ~7;
	return encodeI(offset - (offset >= 2048 ? 2048 : 0), offset >= 2048 ? 28 : 31, 0, 29, 0x13);
}
static uint32_t
encodeMemory(uint32_t isStore, uint32_t nf, uint32_t mop, uint32_t vm, uint32_t rs2, uint32_t width, uint32_t vd) {
	return nf << 29 | mop << 26 | vm << 25 | rs2 << 20 | 29u << 15 | width << 12 | vd << 7 | (isStore ? 0x27u : 0x07u);
}
/* A group base aligned to `group` whose `span` registers end by `limit`; misaligned or overflowing one time in 64. */
static uint32_t placedGroup(uint32_t group, uint32_t span, uint32_t limit) {
	if (below(64) == 0) {
		return below(32);
	}
	return below((limit - span) / group + 1) * group;
}
static uint32_t biasedEmul(uint32_t eewCode) {
	return lmulBiased(situationLmul) + eewCode - situationSew;
}
static uint32_t groupOfBiased(uint32_t biased) {
	return biased > 3 && biased <= 6 ? 1u << (biased - 3) : 1u;
}
/* Fields for a segment of `group`-register fields: one, or up to the eight registers a segment may span. */
static uint32_t segmentFields(uint32_t group) {
	return below(3) == 0 ? 1u : 1u + below(8 / group);
}

/* The memory-modes level: segments, strided, indexed, whole-register, mask and fault-only-first accesses. Loads go
 * below v16 three times in four, so v16 to v31 mostly keep the small words that make sound indices. */
static uint32_t memoryModesInstruction(void) {
	static const uint32_t widths[] = { 0, 5, 6, 7 };
	uint32_t isStore = below(2);
	uint32_t vm = below(3) ? 1u : 0u;
	uint32_t eewCode = below(4);
	uint32_t limit = isStore || below(4) == 0 ? 32u : 16u;
	switch (below(64) == 0 ? 7 : below(7)) {
	case 0:
	case 1: { /* unit-stride and strided, with segments */
		uint32_t group = groupOfBiased(biasedEmul(eewCode));
		uint32_t fields = segmentFields(group);
		uint32_t vd = placedGroup(group, fields * group, limit);
		if (!vm && vd == 0 && below(8)) {
			vd = group * (1 + below((limit - fields * group) / group));
		}
		uint32_t strided = below(2);
		uint32_t base = baseSetup(16);
		if (strided) {
			int32_t stride = below(4) == 0 ? 0 : ((int32_t)below(81) - 40) & (below(2) ? ~((1 << eewCode) - 1) : ~0);
			queue(encodeI(stride, 0, 0, 27, 0x13));
		}
		queue(encodeMemory(isStore, fields - 1, strided ? 2u : 0u, vm, strided ? 27u : 0u, widths[eewCode], vd));
		return base;
	}
	case 2:
	case 3: { /* indexed, ordered and unordered, with segments; the index group is in v16 to v31 */
		uint32_t indexGroup = groupOfBiased(biasedEmul(eewCode));
		uint32_t group = situationGroup();
		uint32_t fields = segmentFields(group);
		uint32_t vs2 = 16 + (below(16) & ~(indexGroup - 1));
		uint32_t vd = placedGroup(group, fields * group, isStore ? 32u : 16u);
		for (int attempt = 0; attempt < 16 && vd < vs2 + indexGroup && vs2 < vd + fields * group; attempt++) {
			vd = placedGroup(group, fields * group, isStore ? 32u : 16u);
		}
		if (!vm && vd == 0 && !isStore && below(8)) {
			vd = group * (1 + below((16 - fields * group) / group));
		}
		queue(encodeMemory(isStore, fields - 1, below(2) ? 1u : 3u, vm, vs2, widths[eewCode], vd));
		return baseSetup(32);
	}
	case 4: { /* whole register */
		static const uint32_t counts[] = { 1, 2, 4, 8 };
		uint32_t count = below(32) ? counts[below(4)] : 1 + below(8);
		uint32_t vd = placedGroup(count, count, limit);
		queue(encodeMemory(isStore, count - 1, 0, below(32) ? 1u : 0u, 8, isStore ? 0u : widths[eewCode], vd));
		return baseSetup(16);
	}
	case 5: /* vlm.v and vsm.v */
		queue(encodeMemory(isStore, 0, 0, 1, 0xb, 0, below(32)));
		return baseSetup(16);
	case 6: { /* fault-only-first, near the window's end one time in two */
		uint32_t group = groupOfBiased(biasedEmul(eewCode));
		uint32_t fields = segmentFields(group);
		uint32_t vd = placedGroup(group, fields * group, limit);
		if (!vm && vd == 0 && below(8)) {
			vd = group * (1 + below((limit - fields * group) / group));
		}
		queue(encodeMemory(0, fields - 1, 0, vm, 0x10, widths[eewCode], vd));
		return baseSetup(2);
	}
	default: /* any memory encoding with a vector width: reserved fields, mew, lumop and sumop */
		queue((uint32_t)(nextRandom() & 0xfff00000u) | widths[eewCode] << 12 | 29u << 15 | below(32) << 7 |
		      (isStore ? 0x27u : 0x07u));
		return baseSetup(16);
	}
}

static const uint32_t integerFunctions[] = { 0x00, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x09, 0x0a, 0x0b };
static const uint32_t shiftFunctions[] = { 0x25, 0x28, 0x29 };
static const uint32_t compareFunctions[] = { 0x18, 0x19, 0x1a, 0x1b, 0x1c, 0x1d, 0x1e, 0x1f };

/* The operand forms the spec lists for each funct6: OPIVV (0), OPIVX (4), OPIVI (3). */
static int formAllowed(uint32_t funct6, uint32_t funct3) {
	switch (funct6) {
	case 0x02:
	case 0x22:
	case 0x23:
	case 0x27:
	case 0x04:
	case 0x05:
	case 0x06:
	case 0x07:
	case 0x1a:
	case 0x1b:
	case 0x12:
	case 0x13:
		return funct3 != 3;
	case 0x03:
	case 0x1e:
	case 0x1f:
		return funct3 != 0;
	default:
		return 1;
	}
}

/* An OPIVV, OPIVX or OPIVI instruction; one in 64 takes a form its funct6 does not have. */
static uint32_t integerInstruction(uint32_t funct6, int destinationIsMask) {
	static const uint32_t forms[] = { 0, 4, 3 };
	uint32_t group = situationGroup();
	uint32_t vm = below(3) ? 1u : 0u;
	uint32_t vs2 = groupRegister(group);
	uint32_t funct3 = forms[below(3)];
	while (below(64) != 0 && !formAllowed(funct6, funct3)) {
		funct3 = forms[below(3)];
	}
	uint32_t vs1 = funct3 == 0 ? groupRegister(group) : funct3 == 4 ? randomRegister() : below(32);
	uint32_t vd = destinationIsMask ? (below(2) ? vs2 : below(32)) : groupRegister(group);
	/* In the .vx and .vi forms vs1 is a scalar register or an immediate, not a vector source. */
	if (destinationIsMask && vd != vs2 && (funct3 != 0 || vd != vs1) && ((vd ^ vs2) & ~(group - 1)) == 0) {
		vd = vs2; /* a mask destination may overlap a source group only at its first register */
	}
	if (destinationIsMask && funct3 == 0 && vd != vs1 && vd != vs2 && ((vd ^ vs1) & ~(group - 1)) == 0) {
		vd = vs1;
	}
	if (!vm && vd == 0 && !destinationIsMask && below(8)) {
		vd = group;
	}
	return encodeVector(funct6, vm, vs2, vs1, funct3, vd);
}

static uint32_t compareInstruction(void) {
	uint32_t group = situationGroup();
	switch (below(4)) {
	case 0: { /* vmerge.v[vxi]m */
		uint32_t vd = groupRegister(group);
		uint32_t funct3 = (uint32_t[]){ 0, 4, 3 }[below(3)];
		uint32_t vs1 = funct3 == 0 ? groupRegister(group) : funct3 == 4 ? randomRegister() : below(32);
		return encodeVector(0x17, 0, groupRegister(group), vs1, funct3, vd == 0 && below(8) ? group : vd);
	}
	case 1: { /* vmv.v.[vxi] */
		uint32_t funct3 = (uint32_t[]){ 0, 4, 3 }[below(3)];
		uint32_t vs1 = funct3 == 0 ? groupRegister(group) : funct3 == 4 ? randomRegister() : below(32);
		return encodeVector(0x17, 1, below(16) ? 0 : below(32), vs1, funct3, groupRegister(group));
	}
	default:
		return integerInstruction(compareFunctions[below(8)], 1);
	}
}

static uint32_t reduceInstruction(uint32_t rd) {
	uint32_t group = situationGroup();
	switch (below(6)) {
	case 0: { /* vmv.x.s, vcpop.m, vfirst.m, and one time in 16 a reserved VWXUNARY0 */
		static const uint32_t unary[] = { 0x00, 0x00, 0x10, 0x11 };
		uint32_t vs1 = below(16) ? unary[below(4)] : below(32);
		return encodeVector(0x10, vs1 == 0 || below(2) ? 1u : 0u, below(32), vs1, 2, rd);
	}
	case 1: /* vmv.s.x */
		return encodeVector(0x10, 1, below(16) ? 0 : below(32), randomRegister(), 6, below(32));
	default: {
		uint32_t vm = below(3) ? 1u : 0u;
		return encodeVector(below(8), vm, groupRegister(group), below(32), 2, below(32));
	}
	}
}

/* An element at the situation's SEW: 0, 1, -1 or the most negative one half the time, since those are the edges of
 * division and of the high half of a product. */
static uint64_t edgeElement(void) {
	uint32_t sew = 8u << situationSew;
	uint64_t mask = sew == 64 ? ~0ull : (1ull << sew) - 1;
	static const uint64_t edges[] = { 0, 1, ~0ull, 0 };
	if (below(2)) {
		uint32_t pick = below(4);
		return pick == 3 ? 1ull << (sew - 1) : edges[pick] & mask;
	}
	return nextRandom() & mask;
}
static uint64_t edgeWord(void) {
	uint32_t sew = 8u << situationSew;
	uint64_t word = 0;
	for (uint32_t shift = 0; shift < 64; shift += sew) {
		word |= edgeElement() << shift;
	}
	return word;
}

/* A multiply, divide or multiply-add, .vv or .vx; one in 64 is an OPMVV or OPMVX funct6 from 0x28 to 0x2f that Zve64x
 * lacks. A .vx divisor is set just before one time in 2: 0, 1, -1 or the most
 * negative element. */
static uint32_t multiplyInstruction(void) {
	static const uint32_t functions[] = { 0x20, 0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x29, 0x2b, 0x2d, 0x2f };
	uint32_t group = situationGroup();
	uint32_t funct6 = below(64) ? functions[below(12)] : 0x28 + below(8);
	/* Zve64x has no high multiply at SEW 64; drawn as often as the rest, it would stop most harts early, so there it is
	 * drawn one time in 16 as often. */
	while (situationSew == 3 && (funct6 == 0x24 || funct6 == 0x26 || funct6 == 0x27) && below(16) != 0) {
		funct6 = functions[below(12)];
	}
	uint32_t funct3 = below(2) ? 2u : 6u;
	uint32_t vm = below(3) ? 1u : 0u;
	uint32_t vd = groupRegister(group);
	if (!vm && vd == 0 && below(8)) {
		vd = group;
	}
	uint32_t vs1 = funct3 == 2 ? groupRegister(group) : randomRegister();
	uint32_t instruction = encodeVector(funct6, vm, groupRegister(group), vs1, funct3, vd);
	if (funct3 == 6 && vs1 != 0 && below(2)) {
		uint32_t sew = 8u << situationSew;
		switch (below(4)) {
		case 0:
			queue(instruction);
			return encodeI(0, 0, 0, vs1, 0x13);
		case 1:
			queue(instruction);
			return encodeI(1, 0, 0, vs1, 0x13);
		case 2:
			queue(instruction);
			return encodeI(-1, 0, 0, vs1, 0x13);
		default:
			queue(encodeI((int32_t)(sew - 1), vs1, 1, vs1, 0x13)); /* slli */
			queue(instruction);
			return encodeI(1, 0, 0, vs1, 0x13);
		}
	}
	return instruction;
}

static int groupsOverlap(uint32_t first, uint32_t firstRegisters, uint32_t second, uint32_t secondRegisters) {
	return first < second + secondRegisters && second < first + firstRegisters;
}
/* A source group of `registers` that stays clear of the group at `avoid`, except one time in 32, when it may
 * overlap it in a way the spec reserves. */
static uint32_t clearOf(uint32_t registers, uint32_t avoid, uint32_t avoidRegisters) {
	uint32_t source = groupRegister(registers);
	for (int tries = 0; tries < 16 && groupsOverlap(source, registers, avoid, avoidRegisters) && below(32); tries++) {
		source = groupRegister(registers);
	}
	return source;
}

/* A narrowing shift or clip (.wv, .wx, .wi); the destination overlaps the wide source only at its lowest register,
 * except rarely. */
static uint32_t narrowInstruction(uint32_t funct6) {
	uint32_t group = situationGroup();
	uint32_t wide = groupOfBiased(lmulBiased(situationLmul) + 1);
	uint32_t vm = below(3) ? 1u : 0u;
	uint32_t funct3 = (uint32_t[]){ 0, 4, 3 }[below(3)];
	uint32_t vs2 = groupRegister(wide);
	uint32_t vd = below(3) == 0 ? vs2 : clearOf(group, vs2, wide);
	if (!vm && vd == 0 && below(8)) {
		vd = vs2 == 0 ? wide : group;
	}
	uint32_t vs1 = funct3 == 0 ? clearOf(group, vs2, wide) : funct3 == 4 ? randomRegister() : below(32);
	return encodeVector(funct6, vm, vs2, vs1, funct3, vd);
}

/* A widening or narrowing instruction: widening add, subtract, multiply and multiply-add, a widening reduction, a
 * narrowing shift, or vzext/vsext. Sources overlap destinations in the ways the spec allows, and rarely in a way it
 * reserves. At SEW 64 every widening and narrowing form is reserved, so there vzext and vsext are drawn instead 15
 * times in 16; at SEW 8 they are reserved, and drawn as rarely. */
static uint32_t widenNarrowInstruction(void) {
	static const uint32_t widenFunctions[] = { 0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x36, 0x37,
		                                       0x38, 0x3a, 0x3b, 0x3c, 0x3d, 0x3e, 0x3f };
	uint32_t biased = lmulBiased(situationLmul);
	uint32_t group = situationGroup();
	uint32_t wide = groupOfBiased(biased + 1);
	uint32_t vm = below(3) ? 1u : 0u;
	uint32_t kind = below(8);
	if (situationSew == 3 && kind < 6 && below(16)) {
		kind = 6 + below(2);
	}
	if (situationSew == 0 && kind >= 6 && below(16)) {
		kind = below(6);
	}
	switch (kind) {
	case 0:
	case 1:
	case 2: {
		uint32_t funct6 = below(64) ? widenFunctions[below(15)] : 0x39;
		uint32_t funct3 = funct6 == 0x3e || below(2) ? 6u : 2u;
		uint32_t vd = groupRegister(wide);
		if (!vm && vd == 0 && below(8)) {
			vd = wide;
		}
		int wideSource = funct6 >= 0x34 && funct6 <= 0x37;
		/* A narrow source may sit in the destination's highest registers when it is a whole register or more. */
		uint32_t highest = vd + wide - group;
		uint32_t vs2 = wideSource ? (below(3) ? clearOf(wide, vd, wide) : vd)
		                          : (biased >= 3 && below(4) == 0 ? highest : clearOf(group, vd, wide));
		uint32_t vs1 = randomRegister();
		if (funct3 == 2) {
			vs1 = biased >= 3 && below(4) == 0 && !(wideSource && groupsOverlap(highest, group, vs2, wide))
			          ? highest
			          : clearOf(group, vd, wide);
			for (int tries = 0; tries < 16 && wideSource && groupsOverlap(vs1, group, vs2, wide) && below(32);
			     tries++) {
				vs1 = clearOf(group, vd, wide);
			}
		}
		return encodeVector(funct6, vm, vs2, vs1, funct3, vd);
	}
	case 3: /* vwredsumu, vwredsum: sail asserts on a misaligned vs2, so it is always aligned here */
		return encodeVector(0x30 + below(2), vm, below(32) & ~(group - 1), below(32), 0, below(32));
	case 4:
	case 5:
		return narrowInstruction(0x2c + below(2));
	default: {
		/* vs1 selects vf8 (2, 3), vf4 (4, 5) or vf2 (6, 7); a factor above SEW / 8 is reserved. */
		uint32_t shift = 1 + below(3);
		while (shift > situationSew && below(16)) {
			shift = 1 + below(3);
		}
		uint32_t selector = 8 - 2 * shift + below(2);
		uint32_t narrow = biased >= shift ? groupOfBiased(biased - shift) : 1;
		uint32_t vd = groupRegister(group);
		if (!vm && vd == 0 && below(8)) {
			vd = group;
		}
		uint32_t vs2 = biased >= shift + 3 && below(3) == 0 ? vd + group - narrow : clearOf(narrow, vd, group);
		return encodeVector(0x12, vm, vs2, selector, 2, vd);
	}
	}
}

/* A fixed-point instruction: saturating add and subtract, vsmul, a scaling shift, an averaging add or subtract, or
 * a narrowing clip; one in 8 is a csrwi of vxrm, vxsat or vcsr, so rounding modes change within a program. The csrwi
 * reads nothing back (rd is x0): Spike's and sail's vxsat differ after a vssubu underflow, and the judge allows that
 * only in vxsat itself. vsmul is
 * reserved at SEW 64, so there it is drawn one time in 16 as often, as narrowing is. */
static uint32_t fixedPointInstruction(void) {
	static const uint32_t functions[] = { 0x20, 0x21, 0x22, 0x23, 0x27, 0x2a, 0x2b };
	static const uint32_t csrs[] = { 0x00a, 0x009, 0x00f };
	uint32_t group = situationGroup();
	switch (below(8)) {
	case 0:
		return encodeCsr(csrs[below(3)], below(8), 5, 0);
	case 1:
	case 2: {
		uint32_t funct3 = below(2) ? 2u : 6u;
		uint32_t vm = below(3) ? 1u : 0u;
		uint32_t vd = groupRegister(group);
		if (!vm && vd == 0 && below(8)) {
			vd = group;
		}
		uint32_t vs1 = funct3 == 2 ? groupRegister(group) : randomRegister();
		return encodeVector(0x08 + below(4), vm, groupRegister(group), vs1, funct3, vd);
	}
	case 3:
		/* Narrowing is reserved at SEW 64 and LMUL 8; there it is drawn one time in 16 as often. */
		if ((situationSew != 3 && situationLmul != 3) || below(16) == 0) {
			return narrowInstruction(0x2e + below(2));
		}
		return integerInstruction(functions[below(4)], 0);
	default: {
		uint32_t funct6 = functions[below(7)];
		while (situationSew == 3 && funct6 == 0x27 && below(16) != 0) {
			funct6 = functions[below(7)];
		}
		return integerInstruction(funct6, 0);
	}
	}
}

/* vadc, vsbc, vmadc or vmsbc. vadc and vsbc take the carry from v0 and have no unmasked form; one in 128 is drawn
 * unmasked anyway. */
static uint32_t carryInstruction(void) {
	uint32_t funct6 = 0x10 + below(4);
	int writesMask = (int)(funct6 & 1);
	uint32_t instruction = integerInstruction(funct6, writesMask);
	if (!writesMask) {
		instruction &= ~(1u << 25);
		if (below(128) == 0) {
			instruction |= 1u << 25;
		}
		uint32_t vd = instruction >> 7 & 31;
		if (vd == 0 && below(16)) {
			instruction = (instruction & ~(31u << 7)) | situationGroup() << 7;
		}
	} else if (below(2)) {
		instruction ^= 1u << 25;
	}
	/* With v0 as the carry, a source in v0 is reserved; at LMUL 8 groupRegister would draw it one time in 13. */
	if (!(instruction >> 25 & 1)) {
		if ((instruction >> 20 & 31) == 0 && below(64)) {
			instruction |= situationGroup() << 20;
		}
		if ((instruction >> 12 & 7) == 0 && (instruction >> 15 & 31) == 0 && below(64)) {
			instruction |= situationGroup() << 15;
		}
	}
	return instruction;
}

/* A mask instruction: a mask logical, vmsbf, vmsof or vmsif, viota, vid, vcpop or vfirst. One in 256 breaks a rule:
 * a masked logical, a destination equal to the source, or a VMUNARY0 selector Zve64x lacks. */
static uint32_t maskInstruction(uint32_t rd) {
	uint32_t group = situationGroup();
	uint32_t vm = below(3) ? 1u : 0u;
	int breaks = below(256) == 0;
	switch (below(8)) {
	case 0:
	case 1:
	case 2:
		return encodeVector(0x18 + below(8), breaks ? 0u : 1u, below(32), below(32), 2, below(32));
	case 3:
	case 4: {
		uint32_t vs2 = below(32);
		uint32_t vd = breaks ? vs2 : (vs2 + 1 + below(31)) % 32;
		if (!vm && vd == 0 && below(16)) {
			vd = vs2 == 1 ? 2 : 1;
		}
		return encodeVector(0x14, vm, vs2, 1 + below(3), 2, vd);
	}
	case 5: {
		uint32_t vd = groupRegister(group);
		if (!vm && vd == 0 && below(16)) {
			vd = group;
		}
		uint32_t vs2 = breaks ? vd : clearOf(1, vd, group);
		return encodeVector(0x14, vm, vs2, 0x10, 2, vd);
	}
	case 6: {
		uint32_t vd = groupRegister(group);
		if (!vm && vd == 0 && below(16)) {
			vd = group;
		}
		return encodeVector(0x14, vm, breaks ? below(32) : 0, breaks ? below(32) : 0x11, 2, vd);
	}
	default:
		return encodeVector(0x10, vm, below(32), 0x10 + below(2), 2, rd);
	}
}

static uint32_t vectorInstruction(uint32_t rd) {
	if (below(10) == 0) {
		return situationConfigure(below(4) ? rd : 0);
	}
	switch (vectorLevel) {
	case LEVEL_CONFIG:
		return configInstruction(rd);
	case LEVEL_LOAD_STORE:
		return memoryInstruction();
	case LEVEL_ARITH: {
		uint32_t funct6 = integerFunctions[below(10)];
		return integerInstruction(funct6, 0);
	}
	case LEVEL_SHIFT:
		return integerInstruction(shiftFunctions[below(3)], 0);
	case LEVEL_COMPARE:
		return compareInstruction();
	case LEVEL_MEMORY_MODES:
		return memoryModesInstruction();
	case LEVEL_MULTIPLY_DIVIDE:
		return multiplyInstruction();
	case LEVEL_WIDEN_NARROW:
		return widenNarrowInstruction();
	case LEVEL_FIXED_POINT:
		return fixedPointInstruction();
	case LEVEL_CARRY:
		return carryInstruction();
	case LEVEL_MASK:
		return maskInstruction(rd);
	default:
		return reduceInstruction(rd);
	}
}

static uint32_t randomInstruction(uint32_t index) {
	uint32_t rd = randomRegister(), rs1 = randomRegister(), rs2 = randomRegister();
	if (spec && below(96) == 0) {
		return reservedInstruction(rd, rs1, rs2);
	}
	if (vectorLevel != LEVEL_NONE && below(3) != 0) {
		return vectorInstruction(rd);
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
	if (argc > 5 && strncmp(argv[5], "vector=", 7) == 0) {
		for (int level = 0; level < (int)(sizeof levelNames / sizeof levelNames[0]); level++) {
			if (strcmp(argv[5] + 7, levelNames[level]) == 0) {
				vectorLevel = level;
			}
		}
		if (vectorLevel == LEVEL_NONE) {
			fprintf(stderr, "unknown vector level %s\n", argv[5] + 7);
			return 2;
		}
		static const uint32_t sews[] = { 0, 1, 2, 3, 0, 1, 2, 3 };
		static const uint32_t lmuls[] = { 0, 1, 2, 3, 5, 6, 7, 0 };
		uint32_t situation = (uint32_t)((strtoull(argv[2], NULL, 0) + 7) % 8);
		situationSew = sews[situation];
		situationLmul = lmuls[situation];
	}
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
		record[28] = guestBase + 14336u; /* x28 and x31 point into the data region and are never written */
		record[30] = guestBase;
		record[31] = guestBase + 12288u;
		/* Outside the vector levels vtype starts illegal, so vector instructions trap until a vsetvl. */
		record[GUESTRV_VTYPE] = 1ull << 63;
		record[GUESTRV_VXRM] = below(4);
		record[GUESTRV_VXSAT] = below(2);
		for (uint32_t word = 0; word < 64; word++) {
			record[GUESTRV_VECTOR_OFFSET + word] = below(2) ? nextRandom() : interestingValue();
		}
		if (vectorLevel == LEVEL_MULTIPLY_DIVIDE || vectorLevel == LEVEL_WIDEN_NARROW ||
		    vectorLevel == LEVEL_FIXED_POINT || vectorLevel == LEVEL_CARRY) {
			for (uint32_t word = 0; word < 64; word++) {
				record[GUESTRV_VECTOR_OFFSET + word] = edgeWord();
			}
		}
		if (vectorLevel == LEVEL_MEMORY_MODES) {
			for (uint32_t word = 32; word < 64; word++) {
				record[GUESTRV_VECTOR_OFFSET + word] = below(256) * 8;
			}
		}
		if (vectorLevel != LEVEL_NONE) {
			record[GUESTRV_VTYPE] = situationVtype();
			record[GUESTRV_VL] = below(2) ? situationVlmax() : below(situationVlmax() + 1);
		}
		record[GUESTRV_PC] = guestBase;
		record[GUESTRV_BUDGET] = budget;
		record[GUESTRV_GUEST_BASE] = guestBase;
		record[GUESTRV_MEM_BYTES] = MEM_WORDS * 4;
		record[GUESTRV_MEM_BASE] = hart * MEM_WORDS;
		if (programWords > 0) {
			memcpy(window, program, sizeof program);
		} else {
			for (uint32_t index = 0; index < CODE_INSTRUCTIONS - 1; index++) {
				if (pendingNext < pendingCount) {
					window[index] = pendingQueue[pendingNext++];
				} else {
					pendingCount = pendingNext = 0;
					window[index] = randomInstruction(index);
				}
			}
			pendingCount = pendingNext = 0;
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
