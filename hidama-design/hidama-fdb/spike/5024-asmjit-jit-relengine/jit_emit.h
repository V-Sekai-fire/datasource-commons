// SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>
// SPDX-License-Identifier: MIT
//
// jit_emit.h — the asmjit JIT backend: the partial evaluator that emits native x86-64 for each
// IDB predicate's specialized evaluator, in place of 5023's C++ source. One build() call assembles
// every specialized function of every rule set into one CodeHolder (so recursion and mutual calls
// are intra-buffer relative calls), reports the emitted machine code's hash and size (for the
// reproducibility proof), and resolves each (ruleset,pred) to a callable entry.
#ifndef JIT_EMIT_H
#define JIT_EMIT_H

#include <cstdint>
#include <map>
#include <memory>
#include <string>

typedef void (*PredFn)(void* ctx, int64_t resultFrame, int64_t a, int64_t b, int* fuel, int depth);

struct JitProgram {
	// opaque asmjit holders kept alive for the lifetime of the emitted code
	struct Impl;
	std::unique_ptr<Impl> impl;

	std::map<std::string, PredFn> entries; // key = "ruleset/pred"
	uint64_t codeHash = 0;                 // FNV-1a over the emitted machine-code bytes
	size_t codeSize = 0;                   // emitted .text size in bytes
	size_t relocCount = 0;                 // relocation entries (0 ⇒ hashed bytes == executed bytes)
	std::string listing;                   // asmjit text listing of the emitted code (evidence)

	JitProgram();
	~JitProgram();
	PredFn entry(const std::string& ruleset, const std::string& pred) const;
};

// Build (emit + relocate) the whole JIT program once.
std::unique_ptr<JitProgram> jitBuild(bool wantListing = false);

#endif
