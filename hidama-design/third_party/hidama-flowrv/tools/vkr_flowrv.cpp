// SPDX-License-Identifier: Apache-2.0
// vkr_flowrv <guest.elf> [--ticks N]: run a compiled behavior-graph guest on FlowRV and print what it wrote.
// A resident guest (one with event/onTick) is given N ticks at 64 Hz, as vkr_native gives them.
#include "flowrv/FlowRV.h"
#include "flowrv/IIoDriver.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iterator>
#include <limits>
#include <vector>
namespace {
struct NoIo : netphys::IIoDriver {
	uint64_t clock = 0;
	uint64_t now_us() override { return clock += 1000; }
	void entropy_feed(const uint8_t*, size_t) override {}
	void random_fill(uint8_t* p_r, size_t p_n) override {
		for (size_t i = 0; i < p_n; i++) {
			p_r[i] = 0;
		}
	}
	size_t udp_poll(uint32_t*, uint16_t*, uint8_t*, size_t) override { return 0; }
	void udp_send(uint32_t, uint16_t, const uint8_t*, size_t) override {}
};
constexpr double TICK_RATE = 64.0;
} // namespace
int main(int argc, char** argv) {
	long tick_limit = 0;
	if (argc == 4 && !strcmp(argv[2], "--ticks")) {
		tick_limit = atol(argv[3]);
	} else if (argc != 2) {
		fprintf(stderr, "usage: vkr_flowrv <guest.elf> [--ticks N]\n");
		return 2;
	}
	std::ifstream f(argv[1], std::ios::binary);
	std::vector<uint8_t> elf((std::istreambuf_iterator<char>(f)), std::istreambuf_iterator<char>());
	netphys::FlowRV machine;
	if (!machine.loadElf(elf)) {
		fprintf(stderr, "vkr_flowrv: cannot load %s\n", argv[1]);
		return 2;
	}
	NoIo io;
	machine.begin(io);
	// A resident guest suspends at each tick hypercall: its text goes out, the host's clock comes in.
	long tick = 0;
	netphys::FlowRV::RunR result;
	while ((result = machine.runSlice(io, 4000000000ULL)) == netphys::FlowRV::R_TICK) {
		std::vector<char> text(machine.tickOutLen);
		if (!text.empty() && !machine.readGuest(machine.tickOutPtr, text.data(), text.size())) {
			fprintf(stderr, "vkr_flowrv: the tick out buffer is outside the guest\n");
			return 3;
		}
		fwrite(text.data(), 1, text.size(), stdout);
		if (tick >= tick_limit || machine.tickInCap < 2 * sizeof(double)) {
			machine.resumeTick(-1);
			continue;
		}
		const double times[2] = { tick / TICK_RATE,
			                      tick == 0 ? std::numeric_limits<double>::quiet_NaN() : 1.0 / TICK_RATE };
		// timeSinceLastTick is NaN on the first tick; timeSinceStart begins at zero.
		tick++;
		if (!machine.writeGuest(machine.tickInPtr, times, sizeof times)) {
			fprintf(stderr, "vkr_flowrv: the tick in buffer is outside the guest\n");
			return 3;
		}
		machine.resumeTick(sizeof times);
	}
	fwrite(machine.capturedStdout.data(), 1, machine.capturedStdout.size(), stdout);
	if (result != netphys::FlowRV::R_EXIT) {
		fprintf(stderr,
		        "vkr_flowrv: no clean exit (pc %llx, unimplemented %llu, last %llx, ecalls %llu)\n",
		        (unsigned long long)machine.pc,
		        (unsigned long long)machine.unimpl,
		        (unsigned long long)machine.lastUnimpl,
		        (unsigned long long)machine.ecalls);
		return 3;
	}
	return machine.exitCode;
}
