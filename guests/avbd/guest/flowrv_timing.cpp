#include "FlowRV.h"
#include <chrono>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <iterator>
#include <map>
struct Io final : netphys::IIoDriver {
	uint64_t clock = 0;
	uint64_t now_us() override { return clock += 1000; }
	void entropy_feed(const uint8_t*, size_t) override {}
	void random_fill(uint8_t* b, size_t n) override { for (size_t i = 0; i < n; i++) b[i] = (uint8_t)i; }
	size_t udp_poll(uint32_t*, uint16_t*, uint8_t*, size_t) override { return 0; }
	void udp_send(uint32_t, uint16_t, const uint8_t*, size_t) override {}
};
// timing <elf> <cubes> <layout> <nosleep 0|1> <ticks>
int main(int argc, char** argv) {
	std::ifstream f(argv[1], std::ios::binary);
	std::vector<uint8_t> elf((std::istreambuf_iterator<char>(f)), {});
	int cubes = atoi(argv[2]), layout = atoi(argv[3]), nosleep = atoi(argv[4]), ticks = atoi(argv[5]);
	Io io;
	netphys::FlowRV m;
	m.loadElf(elf);
	m.begin(io);
	double total_ms = 0, worst = 0; uint64_t total_instr = 0, awake = 0; int counted = 0;
	for (int t = 0; t < ticks; t++) {
		uint64_t before = m.instrs;
		auto start = std::chrono::steady_clock::now();
		static const uint64_t sampleEvery = getenv("PCSAMPLE") ? strtoull(getenv("PCSAMPLE"), nullptr, 10) : 0;
		static std::map<uint64_t, uint64_t> samples;
		auto r = m.runSlice(io, sampleEvery && t >= 10 ? sampleEvery : 4000000000ull);
		while (r == netphys::FlowRV::R_BUDGET && sampleEvery) { samples[m.pc]++; r = m.runSlice(io, sampleEvery); }
		if (t == ticks - 1 && sampleEvery) { FILE* o = fopen("pcsamples.txt", "w"); for (auto& [pc, n] : samples) fprintf(o, "%llx %llu\n", (unsigned long long)pc, (unsigned long long)n); fclose(o); }
		if (r != netphys::FlowRV::R_TICK) { uint32_t w = 0; m.readGuest(m.pc, &w, 4); printf("fault at tick %d pc %llx insn %08x ra %llx instrs %llu\n", t, (unsigned long long)m.pc, w, (unsigned long long)m.x[1], (unsigned long long)m.instrs); fprintf(stderr, "stdout: %s\n", m.capturedStdout.c_str()); return 1; }
		double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start).count();
		uint32_t nact = 0; m.readGuest(m.tickOutPtr + 12, &nact, 4);
		if (t >= 10) { total_ms += ms; total_instr += m.instrs - before; counted++; worst = ms > worst ? ms : worst; awake += nact; }
		std::vector<uint8_t> in(8, 0);
		uint32_t magic = 0x3149504Eu, n = 0; memcpy(&in[0], &magic, 4);
		if (t == 0) {
			n = 1; in.resize(8 + 64, 0); memcpy(&in[4], &n, 4);
			uint32_t op = 2; memcpy(&in[8], &op, 4);
			double p[7] = { (double)cubes, (double)layout, nosleep ? 1.0 : 0.0, 0, 0, 0, 0 };
			memcpy(&in[16], p, sizeof p);
		}
		m.writeGuest(m.tickInPtr, in.data(), in.size());
		m.resumeTick((int64_t)in.size());
	}
	printf("{\"cubes\":%d,\"layout\":%d,\"nosleep\":%d,\"awake_mean\":%.1f,\"instr_per_tick\":%llu,\"ms_mean\":%.3f,\"ms_max\":%.3f,\"ns_per_instr\":%.2f}\n",
	       cubes, layout, nosleep, (double)awake / counted, (unsigned long long)(total_instr / counted), total_ms / counted, worst,
	       1e6 * total_ms / (double)total_instr);
	return 0;
}
