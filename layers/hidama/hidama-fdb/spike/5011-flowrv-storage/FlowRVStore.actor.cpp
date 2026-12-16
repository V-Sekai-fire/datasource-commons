/*
 * FlowRVStore.actor.cpp — RFD66606-5011: the Flow RISC-V interpreter does REAL FDB storage.
 *
 * 5010 proved the RV64I interpreter runs as a Flow actor with a trivial ECALL (delay(0)). This
 * closes the authoritative-zone mechanism: the guest's ECALLs drive the Storage contract against
 * the ambient FoundationDB transaction -- set / commit / get -- and the async ones (commit, get)
 * are a Flow wait() in the interpreter loop, so the guest suspends on the FDB future and resumes
 * with the result. Register-only guest; the "storage" is FDB via host-calls, not guest memory.
 *   op 20 set(a0=index, a1=value)   op 21 commit   op 22 get(a0=index)->a0   op 1 report   op 93 exit
 */
#include "fdbclient/NativeAPI.actor.h"
#include "fdbserver/workloads/workloads.actor.h"
#include "fdbserver/workloads/flowrvstore_guest.h"
#include "flow/Trace.h"
#include "flow/actorcompiler.h" // This must be the last #include.

struct FlowRVStoreWorkload : TestWorkload {
	static constexpr auto NAME = "FlowRVStore";

	std::vector<uint8_t> code;
	int64_t x[32] = {};
	uint64_t pc = 0, report = 0, instrs = 0, ecalls = 0;
	Key prefix;
	bool verified = false;

	FlowRVStoreWorkload(WorkloadContext const& wcx) : TestWorkload(wcx) {
		prefix = "flowrv/"_sr;
		code.assign(FLOWRV_GUEST, FLOWRV_GUEST + sizeof(FLOWRV_GUEST));
	}

	uint32_t fetch(uint64_t a) const {
		uint64_t o = a - FLOWRV_BASE;
		if (o + 4 > code.size()) return 0;
		return code[o] | (code[o+1]<<8) | (code[o+2]<<16) | (uint32_t(code[o+3])<<24);
	}
	Key keyFor(int64_t i) const { return StringRef(format("%s%08lld", prefix.toString().c_str(), (long long)i)); }
	static Value valFor(uint64_t v) { return StringRef(format("%llu", (unsigned long long)v)); }

	enum StepR { OK, ECALL, HALT };
	StepR step() { // full RV64I base decode (same as FlowRV 5010); ECALL handed up to the actor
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
		case 0x37: x[rd] = immU; break;
		case 0x17: x[rd] = (int64_t)pc + immU; break;
		case 0x6f: x[rd] = pc + 4; next = pc + immJ; break;
		case 0x67: { uint64_t t = (a + immI) & ~1ULL; x[rd] = pc + 4; next = t; } break;
		case 0x63: { bool tk=false; switch(f3){ case 0:tk=(a==b);break; case 1:tk=(a!=b);break;
			case 4:tk=(a<b);break; case 5:tk=(a>=b);break; case 6:tk=((uint64_t)a<(uint64_t)b);break;
			case 7:tk=((uint64_t)a>=(uint64_t)b);break; } if(tk) next = pc + immB; } break;
		case 0x13: switch(f3){ case 0: x[rd]=a+immI; break; case 1: x[rd]=(int64_t)((uint64_t)a<<(immI&63)); break;
			case 2: x[rd]=(a<immI); break; case 3: x[rd]=((uint64_t)a<(uint64_t)immI); break;
			case 4: x[rd]=a^immI; break; case 5: x[rd]=((ins>>30)&1)? a>>(immI&63) : (int64_t)((uint64_t)a>>(immI&63)); break;
			case 6: x[rd]=a|immI; break; case 7: x[rd]=a&immI; break; } break;
		case 0x1b: switch(f3){ case 0: x[rd]=(int32_t)(a+immI); break; case 1: x[rd]=(int32_t)((uint32_t)a<<(immI&31)); break;
			case 5: x[rd]=((ins>>30)&1)? (int32_t)((int32_t)a>>(immI&31)) : (int32_t)((uint32_t)a>>(immI&31)); break; } break;
		case 0x33: switch(f3){ case 0: x[rd]=(f7==0x20)?a-b:a+b; break; case 1: x[rd]=(int64_t)((uint64_t)a<<(b&63)); break;
			case 2: x[rd]=(a<b); break; case 3: x[rd]=((uint64_t)a<(uint64_t)b); break; case 4: x[rd]=a^b; break;
			case 5: x[rd]=(f7==0x20)? a>>(b&63) : (int64_t)((uint64_t)a>>(b&63)); break; case 6: x[rd]=a|b; break; case 7: x[rd]=a&b; break; } break;
		case 0x3b: switch(f3){ case 0: x[rd]=(int32_t)((f7==0x20)?(uint32_t)a-(uint32_t)b:(uint32_t)a+(uint32_t)b); break;
			case 1: x[rd]=(int32_t)((uint32_t)a<<(b&31)); break;
			case 5: x[rd]=(f7==0x20)? (int32_t)((int32_t)a>>(b&31)) : (int32_t)((uint32_t)a>>(b&31)); break; } break;
		case 0x73: return ECALL;
		default: return HALT;
		}
		pc = next; x[0] = 0; instrs++;
		return OK;
	}

	Future<Void> start(Database const& cx) override { if (clientId != 0) return Void(); return _run(this, cx); }
	Future<bool> check(Database const& cx) override { if (clientId != 0) return true; return _check(this, cx); }
	void getMetrics(std::vector<PerfMetric>& m) override {}

	ACTOR static Future<Void> _run(FlowRVStoreWorkload* self, Database cx) {
		for (int i = 0; i < 32; i++) self->x[i] = 0;
		self->pc = FLOWRV_BASE;
		state Transaction tr(cx);
		loop {
			StepR r = self->step();
			if (r == HALT) break;
			if (r == ECALL) {
				self->ecalls++;
				uint64_t opn = (uint64_t)self->x[17], a0 = (uint64_t)self->x[10], a1 = (uint64_t)self->x[11];
				if (opn == 20) {                              // set
					tr.set(self->keyFor(a0), valFor(a1));
				} else if (opn == 21) {                       // commit  (async -> wait)
					wait(tr.commit());
					tr = Transaction(cx);                     // fresh read version sees the commit
				} else if (opn == 22) {                       // get     (async -> wait)
					Optional<Value> v = wait(tr.get(self->keyFor(a0)));
					self->x[10] = v.present() ? (int64_t)strtoull(v.get().toString().c_str(), nullptr, 10) : 0;
				} else if (opn == 1) {                        // report
					self->report = a0;
				} else if (opn == 93) {                       // exit
					break;
				}
				self->pc += 4;
			}
			if (self->instrs % 64 == 0) wait(yield());
		}
		uint64_t expect = 0; for (int i = 0; i < 16; i++) expect += (uint64_t)((i<<1)+i+1);
		TraceEvent("FlowRVStoreResult").detail("Report", self->report).detail("Expect", expect).detail("Ecalls", self->ecalls);
		ASSERT(self->report == expect);
		self->verified = true;
		return Void();
	}

	ACTOR static Future<bool> _check(FlowRVStoreWorkload* self, Database cx) {
		state Transaction tr(cx);
		state int i = 0;
		state int present = 0;
		for (; i < 16; i++) {
			loop {
				try {
					Optional<Value> v = wait(tr.get(self->keyFor(i)));
					ASSERT(v.present() && v.get() == valFor((uint64_t)((i<<1)+i+1)));
					present++; break;
				} catch (Error& e) { wait(tr.onError(e)); }
			}
		}
		TraceEvent("FlowRVStoreChecked").detail("Present", present);
		return self->verified && present == 16;
	}
};

WorkloadFactory<FlowRVStoreWorkload> FlowRVStoreWorkloadFactory;
