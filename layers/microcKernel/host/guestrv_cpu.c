/*
 * guestrv_cpu.c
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
 * Runs the C print of GuestRV over a case file and prints "guestrv state <fnv1a>" and "guestrv mem <fnv1a>".
 *
 *   guestrv_cpu <cases.bin> [dump-dir]
 *
 * Freestanding for rv64imac (-DFREESTANDING -DCASES_PATH=...) the case file is linked in and the output goes through
 * Linux ECALLs: GuestRV running as RISC-V content.
 */
#include <stdint.h>

#include "common.h"
#include "guestrv_cases.h"
#include "guestrv_gen.c"

#ifdef FREESTANDING
static long systemCall(long number, long a, long b, long c) {
	register long a7 __asm__("a7") = number;
	register long a0 __asm__("a0") = a;
	register long a1 __asm__("a1") = b;
	register long a2 __asm__("a2") = c;
	__asm__ volatile("ecall" : "+r"(a0) : "r"(a1), "r"(a2), "r"(a7) : "memory");
	return a0;
}
static void writeText(const char* text, long length) {
	systemCall(64, 1, (long)text, length);
}
#define STRINGIFY_INNER(text) #text
#define STRINGIFY(text) STRINGIFY_INNER(text)
__asm__(".section .data\n.balign 8\n.global caseBytes\ncaseBytes:\n.incbin \"" STRINGIFY(CASES_PATH) "\"\n.text\n");
extern uint64_t caseBytes[];
#else
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
static void writeText(const char* text, long length) {
	(void)!write(1, text, (size_t)length);
}
#endif

static void printLine(const char* buffer, uint64_t hash) {
	char line[64];
	long length = 0;
	for (const char* cursor = "guestrv "; *cursor; cursor++) {
		line[length++] = *cursor;
	}
	for (const char* cursor = buffer; *cursor; cursor++) {
		line[length++] = *cursor;
	}
	line[length++] = ' ';
	for (int shift = 60; shift >= 0; shift -= 4) {
		line[length++] = "0123456789abcdef"[(hash >> shift) & 0xf];
	}
	line[length++] = '\n';
	writeText(line, length);
}

static int runCases(uint64_t* bytes) {
	if (bytes[0] != GUESTRV_MAGIC) {
		writeText("bad case file\n", 14);
		return 2;
	}
	uint64_t harts = bytes[1], memWords = bytes[2];
	uint64_t* state = bytes + 3;
	uint32_t* mem = (uint32_t*)(state + harts * GUESTRV_STATE_WORDS);
	for (uint32_t hart = 0; hart < harts; hart++) {
		guestrv_hart(state, mem, hart);
	}
	printLine("state", fnv1a((uint32_t*)state, (uint32_t)(harts * GUESTRV_STATE_WORDS * 2)));
	printLine("mem", fnv1a(mem, (uint32_t)(harts * memWords)));
	return 0;
}

#ifdef FREESTANDING
void _start(void) {
	systemCall(93, runCases(caseBytes), 0, 0);
	for (;;) {
	}
}
#else
int main(int argc, char** argv) {
	if (argc < 2) {
		fprintf(stderr, "usage: guestrv_cpu <cases.bin> [dump-dir]\n");
		return 2;
	}
	FILE* input = fopen(argv[1], "rb");
	if (!input) {
		fprintf(stderr, "cannot open %s\n", argv[1]);
		return 2;
	}
	fseek(input, 0, SEEK_END);
	long size = ftell(input);
	fseek(input, 0, SEEK_SET);
	uint64_t* bytes = malloc((size_t)size);
	if (fread(bytes, 1, (size_t)size, input) != (size_t)size) {
		fprintf(stderr, "short read %s\n", argv[1]);
		return 2;
	}
	fclose(input);
	int result = runCases(bytes);
	if (argc > 2 && result == 0) {
		char path[512];
		uint64_t harts = bytes[1], memWords = bytes[2];
		snprintf(path, sizeof(path), "%s/state.bin", argv[2]);
		FILE* output = fopen(path, "wb");
		fwrite(bytes + 3, 8, harts * GUESTRV_STATE_WORDS, output);
		fclose(output);
		snprintf(path, sizeof(path), "%s/mem.bin", argv[2]);
		output = fopen(path, "wb");
		fwrite(bytes + 3 + harts * GUESTRV_STATE_WORDS, 4, harts * memWords, output);
		fclose(output);
	}
	return result;
}
#endif
