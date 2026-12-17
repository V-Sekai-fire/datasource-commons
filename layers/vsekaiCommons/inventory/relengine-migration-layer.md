# RelEngine as a migration layer

**Status:** Open, a standing requirement · **Tag:** `[design]` · **Contributors:** K. S. Ernest (iFire) Lee; V-Sekai

Relational-logic migration for every persisted-schema change. Any change to a persisted keyspace schema (the
`ent`, `sim`, `build`, or `input` row layout, or a `VERSION` bump) ships a migration written in the
relational-logic language, realized as RelEngine as a layer: lift the fork's deterministic Datalog engine
(`fdbserver/workloads/RelEngine.{h,cpp}`, rules-as-data, bit-identical under Sim2) into `layers/relengine/`,
where it uses only NativeAPI and the keyspace and agrees with the spec rather than including it.

A schema change then carries the new spec and the `VERSION` bump, a migration ruleset stored as RelEngine data
that derives the new-schema facts from the old, and a golden test: old corpus, migrate, bit-identical new
corpus, with a planted control, gated so that a bumped version without a ruleset fails.

The crux is RelEngine's binary EDB facts against tidepool's wide tuple rows, which needs either an adapter or a
widened arity. The first migration to exercise this adds a `VERSION` byte to the `ent` fabric row, which has
none today (`server/fabric.hpp`), taking it from v0 to v1. The core-scaling item does not trigger this, because
it changes only configuration and ephemeral state.
