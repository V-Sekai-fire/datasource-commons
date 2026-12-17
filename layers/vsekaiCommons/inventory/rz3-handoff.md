# Sub-island stage, RZ.3 — handoff

**Status:** Open, the critical-path next step · **Tag:** `[design]` · **Contributors:** K. S. Ernest (iFire) Lee; V-Sekai

A player's authority migrates across copies as its key crosses a range boundary, while its session and its
outbound port stay pinned to the copy it connected to. This is the session-authority split together with the
input queue. The sim-row codec has landed; because a bot-specific server path is blocklisted, that sim-row is
the only route that does not go through a session.

Remaining work:

- The atomic Morton key-move under the owner lease.
- The slot split: session-here with authority-remote, and authority-here with no session.
- The input queue.

The sim-row is written lazily, only in the handoff transaction and never every tick, so it does not double a
player's per-tick mutations against the budget of about 1,000 to 1,200 mutations a commit.
