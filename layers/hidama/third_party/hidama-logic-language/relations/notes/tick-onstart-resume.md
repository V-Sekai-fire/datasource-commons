# Resume: `on tick:` — resident 64 Hz ticking guests

## Goal
Make `.vsrel` programs able to be *ticking* (resident) guests, so the
bounded transition system is authorable end-to-end:
  - `event/onStart` (rel 0) runs once (init).
  - each tick runs the *tick relation* with args `[dt, t]`.
This unlocks temporal verification (invariant over ticks / coinduction).

## Ground truth (already implemented, do NOT re-derive)
The runtime already does everything for ticking. All we add is the text
form + the header field.

### runtime: relations/runtime/vkr_runtime.cpp
- `resident(p_st0)` (line ~391): runs rel 0 once via `run_entry(0,0,st0)`,
  keeps its custom vars into `world` (two alternating keep areas), then a
  loop: `tick_call(obuf,...)` -> host gives `dt` and `t`, then
  `a = run_entry(tick_rel, args, st)` where `args` = float_term(dt) at H[args],
  float_term(t) at H[args+1], and `st` is a fresh state whose var slot carries
  `world`. Stops when host returns <16.
- `tick_rel = W[4]`. If `W[4] == VKR_NONE`, it falls to the non-resident
  path (`kernel(depth_first ? 6 : 2)`).
- tick clock is 64 Hz: `t = native_tick/64.0`, `dt = 1.0/64.0`.
- Native driver `--ticks N` controls how many ticks (`native_ticks`).

### kernel: relations/slang/KanrenSlang/Search.lean cmd 2 (line ~706)
`R[8]=rel, R[9]=args, R[10]=st` then builds a CALL goal:
  H(q+4)=rel, H(q+5)=args, H(q+1)=st   (q = sCALL node; rel table at 5+3*rel)
So the entry is a CALL [rel, args, st] — same shape as an `event/apply` call.

### entry runner (vkrc.cpp `relation(p_g, p_event, ...)`)
- p_event < 0  -> default graph entry: `event/onStart` (rel 0), no params.
- p_event >= 0 -> custom event `p_event`: exactly one `event/receive`,
  params = the event's value-socket keys (sorted), bound as slots.
- rel_tabled[r] gates the purity check: a *tabled* relation may not reach
  debug/log or variable/set. The tick rel is NOT tabled (it is an entry,
  like rel 0), so it may log/set — which is what ticking programs need.

### KHR interactivity spec (KhronosGroup/KHR_interactivity, "On Tick")
`event/onTick` node:
  - output flow: `out`
  - output value sockets: `timeSinceStart`, `timeSinceLastTick` (floats)
Multiple onTick nodes run in JSON order, same values in a tick.

## Wire plan (the actual edits — small)

### 1. vsrel.cpp Translator (done in commit 3f1b912: field added)
   int tick_event = -1;  // custom event index of the onTick entry, or -1
   bool has_tick = false;

### 2. vsrel.cpp translate(): pre-scan + build (implemented)
   - top-level group `on tick:` is parsed like `on start:` (block of goals).
   - In addition to ordinary relations, the graph has two program entries:
     rel 0 = event/onStart (the init body), and a custom event `tick` with
     2 float params.
   - The tick body is the goals after `on tick:`.
   - Build the tick relation's graph piece (float is type index 1 in `GraphB`):
         gb.events.push_back("{id:tick, values:{dt:{type:1}, t:{type:1}}}");
         recv = node(decl("event/receive", "{event:{value:[N]}}")); // N=next_event
         (in the relational main graph)
     and the tick's goals are compiled as a relation body (p_event=N).
   - Set tick_event = N (the zero-based custom-event array index).

### 3. vkrc.cpp compile(): header W[4] (implemented)
   - Find the tick custom event at event index N. Its relation index is
     rel_index[N] (N+1, because rel 0 is start). Compile it with
     p_event=N and leave rel_tabled[rel_index[N]] false so it can log/set.
   - Emit header W[4] = rel_index[N]. If there is no tick event, use VKR_NONE.

   NOTE: rel_index maps custom event index e -> rel number (0=start, e+1 for
   custom events in JSON order). tick rel index = rel_index[tick_event].

## Verification (do these, cheap, no CI needed)
- Build: `g++ -std=c++17 -O2 -Wall -fno-exceptions -fno-rtti -DVSREL_MAIN
   relations/compiler/vsrel.cpp -o vsrel`  (vsrel uses vkr_fail macro, no throw)
- Build: `g++ -std=c++17 -O2 -Wall relations/compiler/vkrc.cpp -o vkrc`
- Build native: `g++ -std=c++17 -O2 -Wall -Wno-unused-function -Wno-unused-variable
   -Wno-unused-but-set-variable -fno-exceptions -fno-rtti -I
   /mnt/fire/4-entities/zone/modules/cassie/thirdparty/slang-prelude
   -DVKR_NATIVE relations/runtime/vkr_runtime.cpp -o vkr_native`
- Tick test: a `on start:` + `on tick:` program logging dt/t each tick.
  The Khronos `event/activation_order_and_onTick` test expects the first tick
  to have `timeSinceStart=0` and `timeSinceLastTick=NaN`; later ticks advance
  at 64 Hz. The native and FlowRV hosts provide those same values. Confirm W[4]
  is the tick relation and that it is untabled; the regression also checks four
  executions and persistent custom-variable state.
  Check W[4] != VKR_NONE (header byte at offset 16..19 little-endian u32 = tick rel).
- FlowRV: `vkr_flowrv <guest.elf> --ticks 4` drives the same resident protocol (the NETPHYS_TICK
  hypercall) and prints the same text as `vkr_native <prog.vkr> --ticks 4`; run_tests.sh compares them.
- Full gate: `relations/tests/run_tests.sh <build-dir>` with FLOWRV_INCLUDE, RVGCC and SLANG_INCLUDE
  set (a Nix shell with `shader-slang` and `pkgsCross.riscv64.stdenv.cc` provides them) and a
  `yamlld_to_json` already in <build-dir> (`lake build yamlld_to_json` in relations/front).

## Why this is the "power" we wanted
A ticking program is a pure, deterministic transition function over the
custom-var state at 64 Hz: state(t+1) = F(state(t), t, dt). Because:
  - the tick rel is an *entry* (not tabled), so it can carry the time params;
  - custom vars persist across ticks (resident keep-area);
  - the host owns the clock (deterministic, no syscall).
Therefore invariants over ticks are provable by induction/coinduction on this
transition system — that is the bounded temporal verification the goal was.
