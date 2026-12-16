// use_differential.cpp -- the cube's interactions as one use(player, cube, interaction) decision.
// rebacApply (NetphysReferee.h) asks cubeUseDecision what a GRAB, TAKE, STATE or RELEASE may write, and the
// rows it then writes must be exactly what the referee wrote before the decision was its own function
// (snapshot below, from hidama-island 60a7d14). Every action code (and one unknown code) runs over every
// holds (9), controls (4) and clock (5) row a cube can have, through both, over MemTxn; the outcome and
// the whole store must match. A planted variant, a TAKE that also takes the hold, must diverge.
#include "island/NetphysReferee.h"
#include "logicstore/MemTxn.h"

#include <coroutine>
#include <cstdint>
#include <cstdio>
#include <map>
#include <optional>
#include <string>

using netphys::ByteString;
using netphys::TxnError;
namespace keys = netphys::keys;

static const uint32_t ZONE = 3;
static const uint32_t GID = 17;
static const uint32_t PLAYER = 7;
static const uint32_t OTHER = 9;

// The referee's decision before it was cubeUseDecision, kept as the oracle.
template <class Txn>
typename Txn::template Result<int> snapshotRebacApply(Txn& p_txn, int p_action, bool p_plantTakeSetsHold) {
	try {
		std::optional<ByteString> holds = co_await p_txn.get(keys::authKey(9, ZONE, GID));
		std::optional<ByteString> owner = co_await p_txn.get(keys::authKey(4, ZONE, GID));
		std::optional<ByteString> clock = co_await p_txn.get(keys::authKey(5, ZONE, GID));
		uint64_t clockValue = clock.has_value() ? keys::parseU64(*clock) : 0;
		uint32_t controller = owner.has_value() ? keys::parseU32(*owner) : 0;
		bool blocked = holds.has_value() && keys::parseU32(*holds) != PLAYER;
		if (p_action == netphys::ACTION_GRAB || p_action == netphys::ACTION_TAKE) {
			if (blocked) {
				co_return netphys::OUT_DENIED;
			}
			if (p_action == netphys::ACTION_GRAB || p_plantTakeSetsHold) {
				p_txn.set(keys::authKey(9, ZONE, GID), keys::valueU32(PLAYER));
			}
			p_txn.set(keys::authKey(4, ZONE, GID), keys::valueU32(PLAYER));
		} else if (p_action == netphys::ACTION_STATE) {
			if (controller != PLAYER) {
				co_return netphys::OUT_DENIED;
			}
			p_txn.set(keys::authKey(2, ZONE, GID), keys::valueU32(PLAYER));
		} else {
			if (!(holds.has_value() && keys::parseU32(*holds) == PLAYER)) {
				co_return netphys::OUT_DENIED;
			}
			p_txn.clear(keys::authKey(9, ZONE, GID));
			p_txn.clear(keys::authKey(4, ZONE, GID));
		}
		p_txn.set(keys::authKey(5, ZONE, GID), keys::valueU64(clockValue + 1));
		co_await p_txn.commit();
		co_return netphys::OUT_COMMITTED;
	} catch (TxnError& error) {
		co_return error.code == netphys::TXN_NOT_COMMITTED ? netphys::OUT_CONFLICT : netphys::OUT_ERR;
	}
}

static std::map<std::string, std::string> seeded(int p_holder, int p_controller, bool p_clock) {
	std::map<std::string, std::string> store;
	if (p_holder != 0) {
		store[keys::authKey(9, ZONE, GID)] = keys::valueU32((uint32_t)p_holder);
	}
	if (p_controller != 0) {
		store[keys::authKey(4, ZONE, GID)] = keys::valueU32((uint32_t)p_controller);
	}
	if (p_clock) {
		store[keys::authKey(5, ZONE, GID)] = keys::valueU64(41);
	}
	return store;
}

// Runs every case through rebacApply and the snapshot; returns how many differ.
static int divergences(bool p_plantTakeSetsHold, bool p_print) {
	int differ = 0;
	const int rows[] = { 0, (int)PLAYER, (int)OTHER };
	for (int action = 0; action <= 4; action++) {
		for (int holder : rows) {
			for (int controller : rows) {
				for (bool clock : { false, true }) {
					std::map<std::string, std::string> current = seeded(holder, controller, clock);
					std::map<std::string, std::string> snapshot = current;
					netphys::CubeAuthority committed;
					MemTxn currentTxn{ &current, {} };
					MemTxn snapshotTxn{ &snapshot, {} };
					int currentOutcome = netphys::rebacApply(currentTxn, ZONE, GID, PLAYER, action, &committed).get();
					int snapshotOutcome = snapshotRebacApply(snapshotTxn, action, p_plantTakeSetsHold).get();
					std::optional<uint32_t> holds =
					    holder != 0 ? std::optional<uint32_t>((uint32_t)holder) : std::optional<uint32_t>{};
					netphys::UseDecision decision =
					    netphys::cubeUseDecision(action, holds, (uint32_t)controller, PLAYER);
					bool same = currentOutcome == snapshotOutcome && current == snapshot &&
					            decision.allowed == (currentOutcome == netphys::OUT_COMMITTED);
					if (!same) {
						differ++;
						if (p_print) {
							std::printf("  DIVERGED action=%d holder=%d controller=%d clock=%d outcome %d vs %d\n",
							            action,
							            holder,
							            controller,
							            (int)clock,
							            currentOutcome,
							            snapshotOutcome);
						}
					}
				}
			}
		}
	}
	return differ;
}

int main() {
	int real = divergences(false, true);
	int planted = divergences(true, false);
	std::printf(
	    "use_differential: %d of 90 cases diverge (want 0); planted TAKE-takes-hold diverges in %d (want > 0)\n",
	    real,
	    planted);
	return real == 0 && planted > 0 ? 0 : 1;
}
