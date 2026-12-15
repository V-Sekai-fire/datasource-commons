/*
 * RFD66606-5003 (U2) — empirical check of the handoff's "no return inside a compound
 * statement -> FAC1000" claim. The stock actorcompiler has explicit loopDepth machinery
 * for returning out of nested loops, so this SHOULD transform cleanly. If it does, the
 * handoff claim is wrong and the emitter does not need that lint.
 */
#include "flow/flow.h"
#include "flow/actorcompiler.h" // This must be the last #include.

Future<int> hostPoll(uint64_t h);

ACTOR Future<int> returnFromInsideLoop(uint64_t h) {
	state int tries = 0;
	loop {
		int s = wait(hostPoll(h));
		tries++;
		if (s == 0)
			return tries; // return from inside a compound statement (a loop)
		if (tries > 100)
			return -1;
	}
}
