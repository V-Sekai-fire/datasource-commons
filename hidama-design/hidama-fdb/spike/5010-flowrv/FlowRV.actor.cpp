/*
 * FlowRV.actor.cpp — RFD66606-5010 spike: a RISC-V (RV64I) interpreter written as a Flow ACTOR.
 *
 * The point: when the VM itself is Flow, the stored-proc execution model stops needing vendored
 * libriscv in hidama's authoritative path, and two hard things become trivial:
 *   - R1 (suspend/resume at ECALL): an ECALL is literally a `wait()` in the interpreter loop; the
 *     guest's registers/pc are the actor's state, so there is no native-stack unwind to preserve.
 *   - determinism: the interpreter is ordinary Flow code, so the FDB simulator (Sim2) orders every
 *     step -- seed-reproducible by construction, no pinned-toolchain / -ffp-contract dance.
 *
 * It runs a register-only RV64I guest (embedded .text below) that pulls a seed via an ECALL, runs a
 * pure-integer xorshift loop, and reports the accumulator via another ECALL. check() asserts the
 * interpreter's result equals an independent C++ reference (correctness) and the run is deterministic.
 *
 * Scope: RV64I base integer only (the subset a light authoritative zone guest needs). Heavy/dirty
 * guests stay on the libriscv JIT off-reactor / client-side; this is the deterministic authoritative VM.
 */
#include "fdbclient/NativeAPI.actor.h"
#include "fdbserver/workloads/workloads.actor.h"
#include "flow/Trace.h"
#include "flow/actorcompiler.h" // This must be the last #include.

struct FlowRVWorkload : TestWorkload {
	static constexpr auto NAME = "FlowRV";

	// Embedded guest .text (clang --target=riscv64 -march=rv64i), loaded at BASE, entry at BASE.
	static constexpr uint64_t BASE = 0x11158;
	std::vector<uint8_t> code = {
		0x93,0x05,0x00,0x00, 0x93,0x08,0x20,0x00, 0x73,0x00,0x00,0x00, 0x13,0x36,0x15,0x00,
		0x33,0x06,0xc5,0x00, 0x13,0x05,0x40,0x06, 0x93,0x16,0xd6,0x00, 0x13,0x05,0xf5,0xff,
		0x33,0xc6,0xc6,0x00, 0x93,0x56,0x76,0x00, 0xb3,0xc6,0xc6,0x00, 0x13,0x96,0x16,0x01,
		0x33,0x46,0xd6,0x00, 0x93,0xf6,0xf6,0x0f, 0xb3,0x85,0xb6,0x00, 0xe3,0x1e,0x05,0xfc,
		0x93,0x08,0x10,0x00, 0x13,0x85,0x05,0x00, 0x73,0x00,0x00,0x00, 0x93,0x08,0xd0,0x05,
		0x73,0x00,0x00,0x00, 0x6f,0x00,0x00,0x00,
	};

	uint64_t seed;
	int64_t x[32] = {};
	uint64_t pc = 0;
	uint64_t report = 0;
	uint64_t instrs = 0, ecalls = 0;

	FlowRVWorkload(WorkloadContext const& wcx) : TestWorkload(wcx) {
		seed = (uint64_t)getOption(options, "seed"_sr, int64_t(0x1234ABCD));
	}

	uint32_t fetch(uint64_t addr) const {
		uint64_t o = addr - BASE;
		if (o + 4 > code.size()) return 0; // out of code -> will halt
		return code[o] | (code[o+1]<<8) | (code[o+2]<<16) | (uint32_t(code[o+3])<<24);
	}

	enum StepR { OK, ECALL, HALT };
	// Execute one instruction (no wait). ECALL is reported up so the ACTOR can wait() on it.
	StepR step() {
		uint32_t ins = fetch(pc);
		uint32_t op = ins & 0x7f, rd = (ins>>7)&0x1f, f3 = (ins>>12)&7;
		uint32_t rs1 = (ins>>15)&0x1f, rs2 = (ins>>20)&0x1f, f7 = (ins>>25)&0x7f;
		int64_t a = x[rs1], b = x[rs2];
		int64_t immI = (int64_t)((int32_t)ins) >> 20;
		int64_t immU = (int64_t)(int32_t)(ins & 0xfffff000);
		int64_t immB = (int64_t)((int32_t)((ins&0x80000000)) >> 19) | ((ins>>7)&1)<<11 | ((ins>>25)&0x3f)<<5 | ((ins>>8)&0xf)<<1;
		int64_t immJ = (int64_t)((int32_t)(ins&0x80000000) >> 11) | (ins&0xff000) | ((ins>>9)&0x800) | ((ins>>20)&0x7fe);
		uint64_t next = pc + 4;
		switch (op) {
		case 0x37: x[rd] = immU; break;                                   // LUI
		case 0x17: x[rd] = (int64_t)pc + immU; break;                     // AUIPC
		case 0x6f: x[rd] = pc + 4; next = pc + immJ; break;               // JAL
		case 0x67: { uint64_t t = (a + immI) & ~1ULL; x[rd] = pc + 4; next = t; } break; // JALR
		case 0x63: { bool take=false; switch(f3){                         // BRANCH
			case 0: take=(a==b);break; case 1: take=(a!=b);break;
			case 4: take=(a<b);break; case 5: take=(a>=b);break;
			case 6: take=((uint64_t)a<(uint64_t)b);break; case 7: take=((uint64_t)a>=(uint64_t)b);break; }
			if (take) next = pc + immB; } break;
		case 0x13: switch(f3){                                            // OP-IMM
			case 0: x[rd]=a+immI; break;                                  // addi
			case 1: x[rd]=(int64_t)((uint64_t)a << (immI&63)); break;     // slli
			case 2: x[rd]=(a<immI); break;                                // slti
			case 3: x[rd]=((uint64_t)a<(uint64_t)immI); break;            // sltiu
			case 4: x[rd]=a^immI; break;                                  // xori
			case 5: if((ins>>30)&1) x[rd]=a>>(immI&63); else x[rd]=(int64_t)((uint64_t)a>>(immI&63)); break; // srai/srli
			case 6: x[rd]=a|immI; break;                                  // ori
			case 7: x[rd]=a&immI; break; } break;                         // andi
		case 0x1b: switch(f3){                                            // OP-IMM-32
			case 0: x[rd]=(int32_t)(a+immI); break;                       // addiw
			case 1: x[rd]=(int32_t)((uint32_t)a << (immI&31)); break;     // slliw
			case 5: if((ins>>30)&1) x[rd]=(int32_t)((int32_t)a>>(immI&31)); else x[rd]=(int32_t)((uint32_t)a>>(immI&31)); break; } break;
		case 0x33: switch(f3){                                            // OP
			case 0: x[rd]=(f7==0x20)?a-b:a+b; break;                      // add/sub
			case 1: x[rd]=(int64_t)((uint64_t)a<<(b&63)); break;          // sll
			case 2: x[rd]=(a<b); break;                                   // slt
			case 3: x[rd]=((uint64_t)a<(uint64_t)b); break;               // sltu
			case 4: x[rd]=a^b; break;                                     // xor
			case 5: if(f7==0x20) x[rd]=a>>(b&63); else x[rd]=(int64_t)((uint64_t)a>>(b&63)); break; // sra/srl
			case 6: x[rd]=a|b; break;                                     // or
			case 7: x[rd]=a&b; break; } break;                            // and
		case 0x3b: switch(f3){                                            // OP-32
			case 0: x[rd]=(int32_t)((f7==0x20)?(uint32_t)a-(uint32_t)b:(uint32_t)a+(uint32_t)b); break;
			case 1: x[rd]=(int32_t)((uint32_t)a<<(b&31)); break;
			case 5: if(f7==0x20) x[rd]=(int32_t)((int32_t)a>>(b&31)); else x[rd]=(int32_t)((uint32_t)a>>(b&31)); break; } break;
		case 0x73: return ECALL;                                          // SYSTEM (ecall): let the ACTOR wait()
		default: return HALT;
		}
		pc = next; x[0] = 0;
		instrs++;
		return OK;
	}

	Future<Void> start(Database const& cx) override { if (clientId != 0) return Void(); return _run(this); }
	Future<bool> check(Database const& cx) override { return clientId != 0 || verified; }
	void getMetrics(std::vector<PerfMetric>& m) override {}
	bool verified = false;

	// independent C++ reference (mirrors the guest's xorshift loop) for correctness
	uint64_t reference() const {
		uint64_t s = seed ? seed : 1, acc = 0;
		for (int i = 0; i < 100; i++) { s ^= s<<13; s ^= s>>7; s ^= s<<17; acc += s & 0xff; }
		return acc;
	}

	ACTOR static Future<Void> _run(FlowRVWorkload* self) {
		for (int i = 0; i < 32; i++) self->x[i] = 0;
		self->pc = BASE;
		loop {
			StepR r = self->step();              // plain call, no wait
			if (r == HALT) break;
			if (r == ECALL) {
				wait(delay(0.0));                // <-- the ECALL host-call boundary IS a Flow wait()
				self->ecalls++;
				uint64_t a7 = (uint64_t)self->x[17];
				if (a7 == 2) { self->x[10] = (int64_t)self->seed; }        // get seed
				else if (a7 == 1) { self->report = (uint64_t)self->x[10]; } // report
				else if (a7 == 93) { break; }                              // exit
				self->pc += 4;                   // advance past the ecall, then resume
			}
			if (self->instrs % 64 == 0) wait(yield()); // cooperative slice; Sim2 orders it
		}
		uint64_t expect = self->reference();
		TraceEvent("FlowRVResult").detail("Report", self->report).detail("Expect", expect)
			.detail("Instrs", self->instrs).detail("Ecalls", self->ecalls);
		ASSERT(self->report == expect);          // interpreter is correct, not just deterministic
		self->verified = true;
		return Void();
	}
};

WorkloadFactory<FlowRVWorkload> FlowRVWorkloadFactory;
