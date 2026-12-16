// SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>
// SPDX-License-Identifier: MIT
//
// tick_cost.cpp - the wall time and instruction count of one zone tick on FlowRV, against the number of
// bodies in the zone. It drives the MuJoCo guest through netphysd's own per-tick function,
// NetphysCore::stepWorldTick, with no FDB and no network, so it measures the physics part of a tick only.
//
//   tick_cost <guest.elf> <scene> <bodies> <ticks> [--paced]
//
// Scenes (all start with netphysd's RESET op, p[0] = bodies):
//   held  layout 0, the layout netphysd's RESET makes; every cube gets a HOLD op every tick, as when every
//         cube in the zone is held by a player. The target circles 5 cm, 0.55 m up, over the cube's slot,
//         as netphys_loadclient streams it. All cubes stay awake and never touch.
//   pile  layout 1: a dense grid that falls into a pile. Contact-rich while it settles, then it sleeps.
//   rest  layout 3: a sparse grid that settles and sleeps. The cost of bodies that are present but idle.
// --paced sleeps to each 15.625 ms deadline and counts the ticks that end after their deadline.
//
// Prints one TSV row per tick: scene, bodies, tick, wall_ns, instructions, awake.
#include "fdbserver/netphys/FlowRV.h"
#include "fdbserver/netphys/IIoDriver.h"
#include "fdbserver/netphys/NetphysCore.h"

#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <fstream>
#include <iterator>
#include <memory>
#include <string>
#include <vector>

namespace {

constexpr double PI = 3.141592653589793;
constexpr uint64_t SLICE_INSTRUCTION_BUDGET = 20000000000ull;
constexpr uint64_t GUEST_ARENA_BYTES = uint64_t(256) * 1024 * 1024;

// Clock and entropy that depend only on a seed, so a run is repeatable.
struct SeededInputOutput final : netphys::IIoDriver {
	uint64_t clock = 0;
	uint64_t state = 0x9e3779b97f4a7c15ull;
	uint64_t now_us() override {
		clock += 1000;
		return clock;
	}
	void entropy_feed(const uint8_t*, size_t) override {}
	void random_fill(uint8_t* r_bytes, size_t p_count) override {
		for (size_t index = 0; index < p_count; index++) {
			state ^= state << 13;
			state ^= state >> 7;
			state ^= state << 17;
			r_bytes[index] = (uint8_t)state;
		}
	}
	size_t udp_poll(uint32_t*, uint16_t*, uint8_t*, size_t) override { return 0; }
	void udp_send(uint32_t, uint16_t, const uint8_t*, size_t) override {}
};

// stepWorldTick needs no transaction; NetphysCore only needs the adapter's Result type to be declared.
struct NoTransaction {
	template <class T>
	using Result = T;
};

enum class Scene { Held, Pile, Rest };

uint64_t monotonicNanoseconds() {
	struct timespec now{};
	clock_gettime(CLOCK_MONOTONIC, &now);
	return (uint64_t)now.tv_sec * 1000000000ull + (uint64_t)now.tv_nsec;
}

void sleepUntil(uint64_t p_deadlineNanoseconds) {
	struct timespec deadline{};
	deadline.tv_sec = (time_t)(p_deadlineNanoseconds / 1000000000ull);
	deadline.tv_nsec = (long)(p_deadlineNanoseconds % 1000000000ull);
	clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &deadline, nullptr);
}

// The Godot-frame (Y up) HOLD target over cube gid's layout-0 slot, as netphys_loadclient streams it.
netphys::WorldOp holdOperation(uint32_t p_gid, double p_seconds) {
	uint32_t index = p_gid - 1;
	uint32_t columnIndex = index % 4;
	uint32_t rowIndex = index / 4;
	double slotX = ((double)columnIndex - 2.0) * 0.35 + 0.175;
	double slotY = ((double)rowIndex - 2.0) * 0.35 + 0.175;
	double phase = 2.0 * PI * 0.5 * p_seconds + 0.7 * (double)index;
	netphys::WorldOp operation;
	operation.opcode = netphys::WORLD_HOLD;
	operation.gid = p_gid;
	operation.p[0] = slotX + 0.05 * std::cos(phase);
	operation.p[1] = 0.55;
	operation.p[2] = -slotY + 0.05 * std::sin(phase);
	operation.p[3] = 1.0;
	return operation;
}

std::vector<netphys::WorldOp> tickOperations(Scene p_scene, uint32_t p_bodies, uint32_t p_tick) {
	std::vector<netphys::WorldOp> operations;
	if (p_tick == 0) {
		netphys::WorldOp reset;
		reset.opcode = netphys::WORLD_RESET;
		reset.p[0] = (double)p_bodies;
		switch (p_scene) {
		case Scene::Held:
			reset.p[1] = 0.0;
			break;
		case Scene::Pile:
			reset.p[1] = 1.0;
			break;
		case Scene::Rest:
			reset.p[1] = 3.0;
			break;
		}
		operations.push_back(reset);
		return operations;
	}
	if (p_scene == Scene::Held) {
		operations.reserve(p_bodies);
		double seconds = (double)p_tick * (double)netphys::TICK_PERIOD_US / 1e6;
		for (uint32_t gid = 1; gid <= p_bodies; gid++) {
			operations.push_back(holdOperation(gid, seconds));
		}
	}
	return operations;
}

bool parseScene(std::string const& p_name, Scene& r_scene) {
	const std::pair<const char*, Scene> names[] = { { "held", Scene::Held },
		                                            { "pile", Scene::Pile },
		                                            { "rest", Scene::Rest } };
	for (std::pair<const char*, Scene> const& name : names) {
		if (p_name == name.first) {
			r_scene = name.second;
			return true;
		}
	}
	return false;
}

} // namespace

int main(int argc, char** argv) {
	Scene scene = Scene::Held;
	if (argc < 5 || !parseScene(argv[2], scene)) {
		std::fprintf(stderr, "usage: tick_cost <guest.elf> held|pile|rest <bodies> <ticks> [--paced]\n");
		return 64;
	}
	uint32_t bodies = (uint32_t)std::strtoul(argv[3], nullptr, 10);
	uint32_t ticks = (uint32_t)std::strtoul(argv[4], nullptr, 10);
	bool paced = argc > 5 && std::strcmp(argv[5], "--paced") == 0;
	std::ifstream file(argv[1], std::ios::binary);
	std::vector<uint8_t> elf((std::istreambuf_iterator<char>(file)), std::istreambuf_iterator<char>());

	SeededInputOutput inputOutput;
	std::unique_ptr<netphys::FlowRV> world = std::make_unique<netphys::FlowRV>();
	world->STACK_BYTES = GUEST_ARENA_BYTES;
	if (elf.empty() || !world->loadElf(elf)) {
		std::fprintf(stderr, "tick_cost: cannot load %s\n", argv[1]);
		return 1;
	}
	world->begin(inputOutput);
	if (world->runSlice(inputOutput, SLICE_INSTRUCTION_BUDGET) != netphys::FlowRV::R_TICK) {
		std::fprintf(stderr, "tick_cost: the guest did not reach its first tick\n");
		return 1;
	}
	netphys::FlowRV* machine = world.get();
	netphys::NetphysCore<NoTransaction> core(inputOutput);
	core.attachWorld(std::move(world));

	std::printf("scene\tbodies\ttick\twall_ns\tinstructions\tawake\n");
	std::vector<netphys::CubePose> poses;
	uint64_t digest = 0;
	uint64_t periodNanoseconds = (uint64_t)netphys::TICK_PERIOD_US * 1000ull;
	uint64_t deadline = monotonicNanoseconds() + periodNanoseconds;
	uint32_t overruns = 0;
	for (uint32_t tick = 0; tick < ticks; tick++) {
		std::vector<netphys::WorldOp> operations = tickOperations(scene, bodies, tick);
		uint64_t instructionsBefore = machine->instrs;
		uint64_t start = monotonicNanoseconds();
		int awake = core.stepWorldTick(operations, poses, digest);
		uint64_t end = monotonicNanoseconds();
		if (awake < 0) {
			std::fprintf(stderr, "tick_cost: the guest faulted at tick %u\n", tick);
			return 1;
		}
		std::printf("%s\t%u\t%u\t%llu\t%llu\t%d\n",
		            argv[2],
		            bodies,
		            tick,
		            (unsigned long long)(end - start),
		            (unsigned long long)(machine->instrs - instructionsBefore),
		            awake);
		if (paced) {
			if (end > deadline) {
				overruns++;
				deadline = end;
			}
			sleepUntil(deadline);
			deadline += periodNanoseconds;
		}
	}
	if (paced) {
		std::fprintf(stderr, "tick_cost: %u of %u ticks ended after their deadline\n", overruns, ticks);
	}
	std::fprintf(stderr, "tick_cost: final digest %016llx, %zu cubes\n", (unsigned long long)digest, poses.size());
	return 0;
}
