// SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>
// SPDX-License-Identifier: MIT
//
// jit_emit.cpp — the partial evaluator, emitting asmjit → native x86-64. Each IDB predicate of each
// rule set becomes one emitted function whose body is the generic evaluateGoal/continueBody
// UNROLLED against that predicate's rules: the rule-table scan, the byte deserialization and the
// generic term-kind dispatch are all gone (they are the code now); rule variables are int64 stack
// slots (-1 = unbound), head and body unification are concrete integer compares, a sub-goal to an
// IDB predicate is a direct relative call to its specialized function and a sub-goal to a stored
// relation is a call to the kept binary-fact primitive rt_edb. Recursion (member, reach, can_view)
// is the function calling itself.
//
// ABI of an emitted predicate (System V AMD64):
//   void pred(JitCtx* ctx, i64 resultFrame, i64 a, i64 b, i32* fuel, i32 depth)
// a / b are value ids or -1 (unbound). Solutions are appended to resultFrame via rt_emit/rt_edb.
// Callee-saved live values: rbx=ctx, r12=resultFrame, r13=fuel ptr, r14d=depth. All runtime calls
// go through the fixed table at [ctx+8*idx], so no absolute/ASLR address is ever baked into code.
#include "jit_emit.h"
#include "jit_rules.h"

#include <asmjit/x86.h>
#include <cassert>
#include <cstdio>
#include <functional>
#include <vector>

using namespace asmjit;

// runtime table indices (must match jitrt.h jitCtxInstallTable)
enum { FN_PUSH = 0, FN_POP = 1, FN_COUNT = 2, FN_A = 3, FN_B = 4, FN_EMIT = 5, FN_EDB = 6, FN_EXT = 7 };

// fixed local slots (bytes, below the saved-register block); dynamic region starts at DYN0
enum { OFF_PA = 0, OFF_PB = 8, OFF_B0 = 16, DYN0 = 16 + 8 * 3 /* after b0,b1,b2 = 40 */ };

static x86::Mem L(int off) { return x86::qword_ptr(x86::rbp, -(48 + off)); } // local at dynamic/fixed off
static x86::Mem Bslot(int v) { return L(OFF_B0 + 8 * v); }

// A per-function bump allocator over the dynamic region; records the high-water mark so the prologue
// can reserve exactly enough. Dry and real passes run the identical sequence, so offsets line up.
struct Frame {
	int dyn = DYN0;
	int maxDyn = DYN0;
	int alloc() {
		int o = dyn;
		dyn += 8;
		if (dyn > maxDyn)
			maxDyn = dyn;
		return o;
	}
};

struct Emitter {
	x86::Assembler* a; // null on the dry (sizing) pass
	const jit::JRuleSet& rs;
	std::vector<std::string> idbs;
	std::map<std::string, Label>& labels; // "ruleset/pred" → entry label
	Frame fr;

	Emitter(x86::Assembler* a_, const jit::JRuleSet& rs_, std::map<std::string, Label>& labels_)
	    : a(a_), rs(rs_), idbs(jit::idbPreds(rs_)), labels(labels_) {}

	Label lab(const std::string& pred) { return labels[rs.name + "/" + pred]; }

	// load a sub-pattern / resolve term into dst; a variable → its binding slot, a constant → fail
	// (no rule in the corpus carries a constant term; interning a runtime string in code is exactly
	// the data dependence we avoid, so a constant would need a separate design).
	void loadTerm(const x86::Gp& dst, const jit::JTerm& t) {
		assert(t.isVar && "constant rule terms are not emitted (none in the corpus)");
		if (a)
			a->mov(dst, Bslot(t.var));
	}

	void emitBody(const jit::JRule& r, size_t idx) {
		if (idx == r.body.size()) {
			// completion: snapshot the head arguments and emit the solution tuple
			if (a) {
				a->mov(x86::rdi, x86::rbx);
				a->mov(x86::rsi, x86::r12);
			}
			loadTerm(x86::rdx, r.head.args[0]);
			loadTerm(x86::rcx, r.head.args[1]);
			if (a)
				a->call(x86::qword_ptr(x86::rbx, 8 * FN_EMIT));
			return;
		}
		const jit::JLit& lit = r.body[idx];
		if (lit.pred == "ext_of") {
			emitExtOf(r, idx);
			return;
		}
		emitSubgoal(r, idx);
	}

	// ext_of(path, out): compute extension of path, bind out, recurse (overwrite-then-restore, the
	// exact semantics of the generic continueBody's ext_of case).
	void emitExtOf(const jit::JRule& r, size_t idx) {
		const jit::JLit& lit = r.body[idx];
		const jit::JTerm& path = lit.args[0];
		const jit::JTerm& out = lit.args[1];
		assert(path.isVar && out.isVar);
		Label done = a ? a->new_label() : Label();
		if (a) {
			a->mov(x86::rax, Bslot(path.var));
			a->cmp(x86::rax, -1);
			a->je(done); // unbound path → no solution (matches resolveTerm failing)
			a->mov(x86::rsi, x86::rax);
			a->mov(x86::rdi, x86::rbx);
			a->call(x86::qword_ptr(x86::rbx, 8 * FN_EXT)); // rax = ext id
		}
		int sv = fr.alloc();
		if (a) {
			a->mov(x86::rcx, Bslot(out.var));
			a->mov(L(sv), x86::rcx);       // save old binding
			a->mov(Bslot(out.var), x86::rax); // b[out] = ext
		}
		emitBody(r, idx + 1);
		if (a) {
			a->mov(x86::rcx, L(sv));
			a->mov(Bslot(out.var), x86::rcx); // restore
			a->bind(done);
		}
		fr.dyn -= 8; // free sv
	}

	// a relation sub-goal: push a frame, solve the sub-goal into it (specialized call for an IDB
	// predicate, rt_edb for a stored relation), then iterate its tuples, unifying each against the
	// literal's argument terms (extending the local bindings), recursing on success, restoring after.
	void emitSubgoal(const jit::JRule& r, size_t idx) {
		const jit::JLit& lit = r.body[idx];
		bool sublIsIdb = false;
		for (auto const& p : idbs)
			if (p == lit.pred)
				sublIsIdb = true;
		int save = fr.dyn;
		int fsub = fr.alloc(), cnt = fr.alloc(), ii = fr.alloc(), vat = fr.alloc(), vbt = fr.alloc();

		if (a) {
			// push a fresh result frame for the sub-goal
			a->mov(x86::rdi, x86::rbx);
			a->call(x86::qword_ptr(x86::rbx, 8 * FN_PUSH));
			a->mov(L(fsub), x86::rax);
			// solve the sub-goal into that frame
			a->mov(x86::rdi, x86::rbx);
			a->mov(x86::rsi, L(fsub));
			if (sublIsIdb) {
				a->mov(x86::rdx, Bslot(lit.args[0].var));
				a->mov(x86::rcx, Bslot(lit.args[1].var));
				a->mov(x86::r8, x86::r13);     // fuel ptr
				a->mov(x86::r9d, x86::r14d);   // depth
				a->dec(x86::r9d);              // depth - 1
				a->call(lab(lit.pred));
			} else {
				a->mov(x86::rdx, (int64_t)jit::predId(lit.pred)); // predId immediate
				a->mov(x86::rcx, Bslot(lit.args[0].var));
				a->mov(x86::r8, Bslot(lit.args[1].var));
				a->call(x86::qword_ptr(x86::rbx, 8 * FN_EDB));
			}
			// cnt = rt_frame_count(ctx, fsub)
			a->mov(x86::rdi, x86::rbx);
			a->mov(x86::rsi, L(fsub));
			a->call(x86::qword_ptr(x86::rbx, 8 * FN_COUNT));
			a->mov(L(cnt), x86::rax);
			a->mov(L(ii), 0);
		}
		Label loop = a ? a->new_label() : Label();
		Label ldone = a ? a->new_label() : Label();
		Label skipIter = a ? a->new_label() : Label();
		if (a) {
			a->bind(loop);
			a->mov(x86::rax, L(ii));
			a->cmp(x86::rax, L(cnt));
			a->jge(ldone);
			// va, vb = the sub-tuple's two values
			a->mov(x86::rdi, x86::rbx);
			a->mov(x86::rsi, L(fsub));
			a->mov(x86::rdx, L(ii));
			a->call(x86::qword_ptr(x86::rbx, 8 * FN_A));
			a->mov(L(vat), x86::rax);
			a->mov(x86::rdi, x86::rbx);
			a->mov(x86::rsi, L(fsub));
			a->mov(x86::rdx, L(ii));
			a->call(x86::qword_ptr(x86::rbx, 8 * FN_B));
			a->mov(L(vbt), x86::rax);
		}
		// per-position unification, saving each bound var for restore after the inner recursion
		std::vector<std::pair<int, int>> saves; // (var index, save slot off)
		for (int ai = 0; ai < 2; ai++) {
			const jit::JTerm& t = lit.args[ai];
			assert(t.isVar);
			int sv = fr.alloc();
			saves.push_back({ t.var, sv });
			if (a) {
				x86::Mem valMem = (ai == 0) ? L(vat) : L(vbt);
				Label bindIt = a->new_label();
				Label doneAi = a->new_label();
				a->mov(x86::rcx, Bslot(t.var));
				a->mov(L(sv), x86::rcx); // save old
				a->cmp(x86::rcx, -1);
				a->je(bindIt);           // unbound → bind
				a->mov(x86::rdx, valMem);
				a->cmp(x86::rcx, x86::rdx);
				a->jne(skipIter);        // bound and differs → this tuple fails
				a->jmp(doneAi);          // bound and equal → keep
				a->bind(bindIt);
				a->mov(x86::rdx, valMem);
				a->mov(Bslot(t.var), x86::rdx);
				a->bind(doneAi);
			}
		}
		emitBody(r, idx + 1);
		if (a) {
			a->bind(skipIter); // success falls through into the restore
			for (auto const& s : saves) {
				a->mov(x86::rcx, L(s.second));
				a->mov(Bslot(s.first), x86::rcx);
			}
			a->mov(x86::rax, L(ii));
			a->add(x86::rax, 1);
			a->mov(L(ii), x86::rax);
			a->jmp(loop);
			a->bind(ldone);
			// pop the sub-goal frame
			a->mov(x86::rdi, x86::rbx);
			a->call(x86::qword_ptr(x86::rbx, 8 * FN_POP));
		}
		fr.dyn = save; // free fsub/cnt/ii/vat/vbt/saves
	}

	// one rule: reset the binding slots, unify the head against the bound pattern positions, run the
	// body; a head mismatch jumps past the body (this rule contributes nothing).
	void emitRule(const jit::JRule& r) {
		Label fail = a ? a->new_label() : Label();
		if (a)
			for (int v = 0; v < r.varCount; v++)
				a->mov(Bslot(v), -1);
		for (int ai = 0; ai < 2; ai++) {
			const jit::JTerm& h = r.head.args[ai];
			assert(h.isVar);
			if (a) {
				x86::Mem patMem = (ai == 0) ? L(OFF_PA) : L(OFF_PB);
				Label skipAi = a->new_label();
				Label bindIt = a->new_label();
				a->mov(x86::rax, patMem);
				a->cmp(x86::rax, -1);
				a->je(skipAi); // pattern position unbound → nothing to unify here
				a->mov(x86::rcx, Bslot(h.var));
				a->cmp(x86::rcx, -1);
				a->je(bindIt);
				a->cmp(x86::rcx, x86::rax);
				a->jne(fail);
				a->jmp(skipAi);
				a->bind(bindIt);
				a->mov(Bslot(h.var), x86::rax);
				a->bind(skipAi);
			}
		}
		emitBody(r, 0);
		if (a)
			a->bind(fail);
	}

	// the whole predicate function: fuel/depth guards, the rules, then the EDB union (facts for this
	// predicate name, read through the same primitive — facts stay data).
	void emitPred(const std::string& pred, int frameSize) {
		Label ret = a ? a->new_label() : Label();
		if (a) {
			a->bind(lab(pred));
			a->push(x86::rbp);
			a->mov(x86::rbp, x86::rsp);
			a->push(x86::rbx);
			a->push(x86::r12);
			a->push(x86::r13);
			a->push(x86::r14);
			a->push(x86::r15);
			a->sub(x86::rsp, frameSize);
			a->mov(x86::rbx, x86::rdi);      // ctx
			a->mov(x86::r12, x86::rsi);      // resultFrame
			a->mov(L(OFF_PA), x86::rdx);     // pattern a
			a->mov(L(OFF_PB), x86::rcx);     // pattern b
			a->mov(x86::r13, x86::r8);       // fuel ptr
			a->mov(x86::r14d, x86::r9d);     // depth
			a->cmp(x86::dword_ptr(x86::r13), 0);
			a->jle(ret);                     // *fuel <= 0 → return (no edb either)
			a->dec(x86::dword_ptr(x86::r13));// --*fuel
		}
		Label skipRules = a ? a->new_label() : Label();
		if (a) {
			a->cmp(x86::r14d, 0);
			a->jle(skipRules); // depth <= 0 → skip rules, still do the EDB union
		}
		for (auto const& r : rs.rules)
			if (r.head.pred == pred)
				emitRule(r);
		if (a) {
			a->bind(skipRules);
			// EDB union for this predicate: rt_edb(ctx, resultFrame, predId(pred), pa, pb)
			a->mov(x86::rdi, x86::rbx);
			a->mov(x86::rsi, x86::r12);
			a->mov(x86::rdx, (int64_t)jit::predId(pred));
			a->mov(x86::rcx, L(OFF_PA));
			a->mov(x86::r8, L(OFF_PB));
			a->call(x86::qword_ptr(x86::rbx, 8 * FN_EDB));
			a->bind(ret);
			a->add(x86::rsp, frameSize);
			a->pop(x86::r15);
			a->pop(x86::r14);
			a->pop(x86::r13);
			a->pop(x86::r12);
			a->pop(x86::rbx);
			a->pop(x86::rbp);
			a->ret();
		}
	}

	// dry pass (a == null): run the identical allocation sequence to find the frame high-water mark.
	int sizePred(const std::string& pred) {
		fr = Frame();
		for (auto const& r : rs.rules)
			if (r.head.pred == pred) {
				fr.dyn = DYN0; // each rule starts fresh; maxDyn keeps the running peak
				emitBody(r, 0);
			}
		int need = fr.maxDyn;
		return ((need + 15) / 16) * 16 + 8; // ≡ 8 (mod 16) so rsp is 16-aligned at calls
	}
};

struct JitProgram::Impl {
	JitRuntime rt;
	CodeHolder code;
	StringLogger logger;
};

JitProgram::JitProgram() : impl(new Impl) {}
JitProgram::~JitProgram() = default;

PredFn JitProgram::entry(const std::string& ruleset, const std::string& pred) const {
	auto it = entries.find(ruleset + "/" + pred);
	return it == entries.end() ? nullptr : it->second;
}

static uint64_t fnv1a(const uint8_t* p, size_t n) {
	uint64_t h = 1469598103934665603ull;
	for (size_t i = 0; i < n; i++) {
		h ^= p[i];
		h *= 1099511628211ull;
	}
	return h;
}

std::unique_ptr<JitProgram> jitBuild(bool wantListing) {
	auto prog = std::make_unique<JitProgram>();
	auto& I = *prog->impl;
	I.code.init(I.rt.environment());
	if (wantListing) {
		I.logger.add_flags(FormatFlags::kMachineCode);
		I.code.set_logger(&I.logger);
	}
	x86::Assembler a(&I.code);

	auto rulesets = jit::jitRuleSets();

	// one label per (ruleset, pred) so forward and recursive calls resolve within the buffer
	std::map<std::string, Label> labels;
	for (auto const& rs : rulesets)
		for (auto const& pred : jit::idbPreds(rs))
			labels[rs.name + "/" + pred] = a.new_label();

	// dry pass per predicate → frame size; then the real emission
	for (auto const& rs : rulesets) {
		for (auto const& pred : jit::idbPreds(rs)) {
			Emitter dry(nullptr, rs, labels);
			int fs = dry.sizePred(pred);
			Emitter em(&a, rs, labels);
			em.fr = Frame();
			em.emitPred(pred, fs);
		}
	}

	// hash the emitted machine code before relocation (no absolute addresses are baked in, so this
	// is the bytes that will execute): proves codegen is a pure function of the rule set.
	CodeBuffer& buf = I.code.text_section()->buffer();
	prog->codeSize = buf.size();
	prog->codeHash = fnv1a(buf.data(), buf.size());
	prog->relocCount = I.code.reloc_entries().size();
	if (wantListing)
		prog->listing = I.logger.data();

	// relocate into executable memory and resolve the entries
	void* base = nullptr;
	if (I.rt.add(&base, &I.code) != kErrorOk) {
		fprintf(stderr, "asmjit add failed\n");
		return nullptr;
	}
	uint8_t* b = (uint8_t*)base;
	for (auto const& kv : labels) {
		uint64_t off = I.code.label_offset_from_base(kv.second);
		prog->entries[kv.first] = (PredFn)(b + off);
	}
	return prog;
}
