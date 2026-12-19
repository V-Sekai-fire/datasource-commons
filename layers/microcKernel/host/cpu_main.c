/*
 * cpu_main.c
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
 * Runs the work-item-loop prints of the MicroC kernels and prints "<kernel> <buffer> <fnv1a>". Builds natively, and
 * freestanding for rv64imac (no libc: its own _start, write and exit through Linux ECALLs).
 */
#include <stdint.h>

#include "common.h"
#include "kernels_gen.c"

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
#else
#include <unistd.h>
static void writeText(const char* text, long length) {
	(void)!write(1, text, (size_t)length);
}
#endif

static void printLine(const char* kernel, const char* buffer, uint64_t hash) {
	char line[128];
	long length = 0;
	for (const char* cursor = kernel; *cursor; cursor++) {
		line[length++] = *cursor;
	}
	line[length++] = ' ';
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

static uint32_t a[256], b[256], c[256], input[512], output[2];

static void fill(uint32_t* words, uint32_t count, int key) {
	for (uint32_t index = 0; index < count; index++) {
		words[index] = key < 0 ? 0u : generateWord((uint32_t)key, index);
	}
}

static int runAll(void) {
	fill(a, 256, 0);
	fill(b, 256, 1);
	fill(c, 256, -1);
	vector_add_run(a, b, c);
	printLine("vector_add", "a", fnv1a(a, 256));
	printLine("vector_add", "b", fnv1a(b, 256));
	printLine("vector_add", "c", fnv1a(c, 256));
	fill(input, 512, 2);
	fill(output, 2, -1);
	tree_sum_run(input, output);
	printLine("tree_sum", "input", fnv1a(input, 512));
	printLine("tree_sum", "output", fnv1a(output, 2));
	return 0;
}

#ifdef FREESTANDING
void _start(void) {
	systemCall(93, runAll(), 0, 0);
	for (;;) {
	}
}
#else
int main(void) {
	return runAll();
}
#endif
