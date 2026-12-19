/*
 * common.h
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

/* The input generator and the hash, identical to MicroCKernel.generate and MicroCKernel.fnv1a in Lean. */
#pragma once
#include <stdint.h>

static inline uint32_t generateWord(uint32_t key, uint32_t index) {
	return ((index + key * 0x9E3779B9u) * 2654435761u) ^ ((index * (key + 1u)) >> 3);
}

static inline uint64_t fnv1a(const uint32_t* words, uint32_t count) {
	uint64_t hash = 0xcbf29ce484222325ull;
	for (uint32_t index = 0; index < count; index++) {
		for (uint32_t shift = 0; shift < 32; shift += 8) {
			hash = (hash ^ ((words[index] >> shift) & 0xffu)) * 0x100000001b3ull;
		}
	}
	return hash;
}
