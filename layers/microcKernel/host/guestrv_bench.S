//
// guestrv_bench.S
//
// This source file is part of the FoundationDB open source project
//
// Copyright 2013-2026 Apple Inc. and the FoundationDB project authors
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
//

// The speed program: c[i] = (a[i] + 3 b[i]) ^ (a[i] >> 5) over 256 words, the function of the vector_add kernel, so
// GuestRV running it can be timed against that kernel's SPIR-V. x31 points at the data region (guestrv_cases).
	.option norvc
	.text
	.globl _start
_start:
	li x10, 256
	mv x11, x31
	addi x12, x31, 1024
	addi x13, x31, -2048
loop:
	lw x5, 0(x11)
	lw x6, 0(x12)
	slli x7, x6, 1
	add x7, x7, x6
	add x7, x7, x5
	srliw x8, x5, 5
	xor x7, x7, x8
	sw x7, 0(x13)
	addi x11, x11, 4
	addi x12, x12, 4
	addi x13, x13, 4
	addi x10, x10, -1
	bnez x10, loop
	ecall
