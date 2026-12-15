# Our interpretation of the MMO-challenge rules

How tidepool-fire reads the vendored rules in [`rules/`](rules/) (`CORE.md`, `PROTOCOL.md`, `core.json`,
`PRD.md`, from `V-Sekai-fire/mmo-server-challenge@1201feb` — see [`rules/PROVENANCE.md`](rules/PROVENANCE.md)).

The rules are the authority. This file records how we turn each pass mark into a check, and where we had to
make a judgement call, so drift between the rules and our referee is visible. Until the pull request, our
own `tidepool_bot` is the only referee; the official `tide-bot` is not run locally (`PLAN.md`).

Line cites are `CORE.md:<n>` (vendored copy) and `tidepool_bot.cpp:<n>`
(`tidepool-fire/bot/tidepool_bot.cpp`). Constants are the block at `tidepool_bot.cpp:59–72`, which the
comment there calls the same numbers as the rules' "Limits".

## Pass marks → checks

| CORE.md pass mark                                                          | Our constant(s)                                                       | Where checked                                                       | Trace event                    |
| -------------------------------------------------------------------------- | --------------------------------------------------------------------- | ------------------------------------------------------------------- | ------------------------------ |
| Tick jitter p95 < 50 ms, p99 < 100 ms (`CORE.md:159`)                      | `JITTER_P95/99_MILLISECONDS = 50/100` (`:59`)                         | `verdict()` `:631`, `:642`                                          | `TidepoolBotTiming`            |
| Input latency p95 < 100 ms, p99 < 150 ms (`CORE.md:160`)                   | `LATENCY_P95/99_MILLISECONDS = 100/150` (`:60`)                       | `:632`, `:642`                                                      | `TidepoolBotTiming`            |
| Coverage: missed+dropped < 0.5% (`CORE.md:161`)                            | `COVERAGE_MAXIMUM_MISSED = 0.005` (`:61`)                             | `:642` (`missedShare`)                                              | `TidepoolBotTiming`            |
| Coverage: ≥ 99.9% of HELLOs welcomed within 2 s (`CORE.md:161`)            | `WELCOMED_MINIMUM = 0.999`, `WELCOME_SECONDS = 2.0` (`:62–63`)        | record `:267`, verdict `:643`                                       | `TidepoolBotCheck` Welcomed    |
| Visibility: ≥ 99.9% of checks pass (`CORE.md:162`)                         | `VISIBILITY_MINIMUM = 0.999` (`:64`)                                  | near `:590`/`:654`, far `:596`/`:655`                               | VisibilityNear / VisibilityFar |
| Visibility: ≤ 0.01% beyond 155.5 units (`CORE.md:162`, `:148`)             | `BEYOND_MAXIMUM = 0.0001`, `BEYOND_DISTANCE = 155.5` (`:65`, `:69`)   | record `:560`, verdict `:656`                                       | NobodyBeyond155                |
| Near every tick, far ≥ every 4th tick (`CORE.md:65`, `:148`)               | `FAR_EVERY = 4`, `HISTORY = 8` (`:71–72`)                             | `:572`, `:593`, tick gating `:604`                                  | VisibilityNear / VisibilityFar |
| Exact rules ≤ 0.2% wrong (`CORE.md:163`)                                   | `EXACT_MAXIMUM_WRONG = 0.002`, `POSITION_TOLERANCE = 0.01` (`:66–67`) | positions `:350`/`:561`/`:645`; moveAcks `:358`; and the rows below | PositionsExact, etc.           |
| Hotspot at the seeded position, 0.5-unit tolerance (`CORE.md:150`, `:119`) | `HOTSPOT_TOLERANCE = 0.5` (`:68`)                                     | record `:307`, verdict `:647`                                       | Hotspot                        |
| USE answered within 2 ticks (`CORE.md:149`)                                | `core().reply_ticks` (from `core.json`), `EXACT_MAXIMUM_WRONG`        | record `:289`, verdict `:648`                                       | UseAnswered                    |
| USE balances exact (`CORE.md:149`, `:115`)                                 | `EXACT_MAXIMUM_WRONG`                                                 | record `:294`, verdict `:649`                                       | UseBalance                     |
| Too-early USE → `REJECT(0x03, 15)` (`CORE.md:152`, `:95`)                  | `reason::TOO_SOON`, `EXACT_MAXIMUM_WRONG`                             | record `:318`, verdict `:650`                                       | EarlyUseRejected               |
| LAYER not allowed here → `REJECT(0x04, 16)` (`CORE.md:46`, `:96`)          | `reason::LAYER`, `EXACT_MAXIMUM_WRONG`                                | record `:321`, verdict `:651`                                       | LayerRejected                  |
| Odds within 5σ of `core.json`; a failure zeroes the run (`CORE.md:164`)    | `ODDS_SIGMA = 5.0` (`:70`)                                            | `:663–674`                                                          | `TidepoolBotCheck` Odds        |
| Datagrams ≤ 1,400 bytes (`CORE.md:71`, `:151`)                             | `DATAGRAM_MAXIMUM` (PROTOCOL.md)                                      | record `:182`                                                       | datagram size                  |

`core.json`-sourced numbers (`tick_hz`, `reply_ticks`, outcome weights) are read from the vendored data, not
hard-coded — in keeping with "no arbitrary constants" (a number comes from the contract, a knob, or a
measurement).

## Judgement calls and known gaps

- **Bot seed must equal the server's `HOTSPOT_SEED`.** The referee derives the expected hotspot from its own
  `--seed` (`HotspotPath expected(seed, map)`, `tidepool_bot.cpp:304–308`); the server takes `HOTSPOT_SEED`
  from the environment. They are independent inputs, so a run must pass the **same** value to both
  (our local run uses 42) or the Hotspot check fails even on a correct server. This is a harness
  requirement, not a rule the server can satisfy on its own.
- **`REJECT(0x04, 17)` (locked layer) is not exercised by our referee.** The bot probes only too-early USE
  (reason 15) and not-allowed-here LAYER (reason 16); it has no reason-17 probe. `CORE.md:48` requires the
  17 reply, and `CORE.md:48`/`:142` only test it _on a map with locked layers_ where a free-reachable cell
  allows a locked layer. On a map without such a cell the check is not required — so this gap is acceptable
  **iff** the Tidepool terrain we run has no locked-layer-reachable cell. **Verify against the terrain before
  relying on it**; if the map ever gains locked layers, the referee needs a reason-17 probe.
- **GOLD (exhaustive visibility) is our own term, stricter than the rule.** `CORE.md:162` passes at
  ≥ 99.9% of visibility _checks_. Our intended GOLD gate (`PLAN.md`) checks every player against every player
  the rules say they should see, exhaustively rather than sampled. GOLD ⊇ the rule: passing GOLD implies the
  99.9% mark, not the reverse. The current `tidepool_bot` computes visibility over all tracked bots
  (`:543–596`); "GOLD" as a distinct exhaustive-at-scale gate is a Sim2-workload item, not yet built.
- **"Not checked by the bots" items** (`CORE.md:166`: INFO-before-first-position order, LEAVE timing,
  dropping a client on a malformed core frame) are reviewed, not load-tested. We still implement them; the
  referee records `informedFirst` (`:397`) and `frames` validity (`:410–464`) as evidence, but a failure
  there is not itself a scored pass mark.
- **Confidence intervals vs. hard caps.** We treat the pass marks as hard caps on a step window, matching the
  rules' "per step window" framing (`CORE.md:155`); the "single miss forgiven as a bot-side race"
  allowance (`CORE.md:163`) is subsumed by the ≤ 0.2% budget, not special-cased.
