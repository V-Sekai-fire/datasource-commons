#include "flow/flow.h"
#include "flow/actorcompiler.h" // This must be the last #include.

ACTOR Future<int> hidamaSum(int n) {
	state int total = 0;
	state int i = 0;
	for (; i < n; i++) {
		wait(delay(0.0));
		total += i;
	}
	return total;
}
