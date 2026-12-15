/*
 * RFD66606-5003 (U2) — a genuinely malformed emitter output. An ACTOR declared to return
 * Future<int> but with no return on a path: the stock actorcompiler must reject it. This
 * pins a real invariant the emitter lint should mirror ("every emitted ACTOR returns a
 * value"), in place of the handoff's non-existent "FAC1000".
 */
#include "flow/flow.h"
#include "flow/actorcompiler.h" // This must be the last #include.

Future<int> hostGet(uint64_t key);

ACTOR Future<int> missingReturn(uint64_t key) {
	int v = wait(hostGet(key));
	(void)v;
	// no return statement -> actorcompiler error: "Actor missingReturn fails to return a value"
}
