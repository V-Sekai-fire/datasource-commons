# The recovery freeze is masked, demonstrated

**Status:** Blocked on a client-prediction build · **Tag:** `[design]` · **Contributors:** K. S. Ernest (iFire) Lee; V-Sekai

The client dead-reckons from the packet's `vel` and `accel` across the roughly 3 to 4 second transaction-system
recovery, so a player sees motion rather than a hard freeze, and the server reconciles on resume. This is
blocked on a client-prediction build: the browser avatar does not dead-reckon today, which is a change in
`web/app.js`.

Resolving step: build the prediction, then a gate that kills an `fdbserver` mid-playthrough and asserts the
client keeps moving within tolerance. The control turns prediction off, and the freeze becomes visible again.
