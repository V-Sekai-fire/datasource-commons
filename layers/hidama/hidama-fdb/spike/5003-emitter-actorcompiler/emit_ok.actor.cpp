/*
 * RFD66606-5003 (U2) — representative emitter output.
 *
 * This is the shape the Lean handle-based AST emits: Flow-awareness is emitter sugar over
 * a handle model, with NO new AST node kinds. It exercises all four lowerings so the spike
 * confirms the *stock* FDB actorcompiler accepts them:
 *   - handles         : pointers/FFI/structs/strings are opaque uint ids + host-calls
 *   - await  -> wait(): any function transitively containing one is emitted ACTOR/Future
 *   - retry  -> loop  : the host-call returns a status code (shim turns Flow Error->code),
 *                       so there are no exceptions in the AST
 *   - choose -> select: when(...) over futures, dispatched by an ordinary branch
 *
 * The host-call shim is declared, not defined: actorcompiler is a source-to-source pass and
 * only needs the ACTOR/state/wait/choose/when syntax to be well-formed.
 */
#include "flow/flow.h"
#include "flow/actorcompiler.h" // This must be the last #include.

typedef uint64_t Handle; // every non-scalar is a handle (uint id into host tables)

enum Status { OK = 0, CONFLICT = 1020, COMMIT_UNKNOWN = 1021 };

// Host-call shim (emitter-generated in the real build). Async ops return a Future.
Future<Handle> hostGet(Handle tr, Handle key);     // async  -> wait
Future<int>    hostCommit(Handle tr);              // async  -> wait, returns a status code
Future<Handle> hostWatch(Handle tr, Handle key);   // async  -> wait
Handle         hostDecode(Handle valueHandle);     // sync   -> plain call
Handle         hostBeginTxn();                      // sync

// await: a value wait. The function auto-promotes to ACTOR because it transitively waits.
ACTOR Future<Handle> getValue(Handle tr, Handle key) {
	Handle v = wait(hostGet(tr, key));
	return hostDecode(v);
}

// retry: an ordinary loop over a status code -- no try/catch, no exceptions in the AST.
ACTOR Future<Void> commitWithRetry(Handle tr) {
	state int status = CONFLICT;
	loop {
		int s = wait(hostCommit(tr));
		status = s;
		if (status != CONFLICT)
			break;
	}
	return Void();
}

// choose: a select over a future array, dispatched by a branch. `state` survives the waits.
ACTOR Future<int> raceGetOrWatch(Handle tr, Handle key) {
	state int winner = -1;
	choose {
		when(Handle v = wait(hostGet(tr, key))) {
			winner = 0;
			(void)v;
		}
		when(Handle w = wait(hostWatch(tr, key))) {
			winner = 1;
			(void)w;
		}
	}
	return winner;
}

// A composed actor: handles threaded through, one await, one retry, one choose.
ACTOR Future<int> storedProc(Handle key) {
	state Handle tr = hostBeginTxn();
	Handle v = wait(getValue(tr, key));
	wait(commitWithRetry(tr));
	int who = wait(raceGetOrWatch(tr, key));
	(void)v;
	return who;
}
