/*
 * guestrv_cases.h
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
 * The GuestRV case file, read by every path (the Lean gold, the C print, the Slang print, FlowRV):
 *
 *   uint64 magic, hartCount, memWords      then  uint64 state[hartCount * 128]  then  uint32 mem[hartCount * memWords]
 *
 * A hart's state is x0..x31, then pc, status, count, budget, guestBase, memBytes, memBase, cause, vl, vtype, vstart,
 * vxrm, vxsat (GuestRV.stateFields), then from word 64 the vector registers v0..v31, two words each (VLEN 128); its
 * memory is the window mem[memBase, memBase + memWords) holding guest addresses [guestBase, guestBase +
 * memBytes).
 */
#pragma once
#include <stdint.h>

#define GUESTRV_MAGIC 0x3156525453455547ull /* "GUESTRV1" */
#define GUESTRV_STATE_WORDS 128u
#define GUESTRV_VECTOR_OFFSET 64u
#define GUESTRV_HEADER_BYTES 24u

enum {
	GUESTRV_PC = 32,
	GUESTRV_STATUS = 33,
	GUESTRV_COUNT = 34,
	GUESTRV_BUDGET = 35,
	GUESTRV_GUEST_BASE = 36,
	GUESTRV_MEM_BYTES = 37,
	GUESTRV_MEM_BASE = 38,
	GUESTRV_CAUSE = 39,
	GUESTRV_VL = 40,
	GUESTRV_VTYPE = 41,
	GUESTRV_VSTART = 42,
	GUESTRV_VXRM = 43,
	GUESTRV_VXSAT = 44,
};
