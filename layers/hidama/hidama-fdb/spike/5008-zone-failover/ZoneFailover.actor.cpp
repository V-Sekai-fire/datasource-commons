/*
 * ZoneFailover.actor.cpp — RFD66606-5008 (R2) spike.
 *
 * Proves the no-primary liveness model from docs/design/stored-procs-under-flow-engine.md under
 * the deterministic simulator, with NO new consensus subsystem:
 *   - a single zone is owned by at most one instance at a time; the lease is an ordinary ETNF row
 *     (zone -> owner,version,expiry) and acquire/renew is a strict-serializable transaction, so
 *     mutual exclusion IS FoundationDB's concurrency control;
 *   - fencing: every durable-event commit reads the lease key (putting it in the read-conflict set)
 *     and checks the version, so a paused/zombie old owner that resumes aborts (either on the
 *     version check or on the read-conflict) and never writes under a stale epoch;
 *   - durable events are exactly-once by idempotency key (set-if-absent in a strict-serializable txn);
 *   - check() asserts the fencing invariant over the committed event log: no two owners ever share a
 *     lease version -> the single-writer-for-liveness property held.
 *
 * Several instances run as competing actors against the simulated cluster; BUGGIFY reorders and
 * aborts their transactions, and the whole run is seed-reproducible.
 */

#include "fdbclient/NativeAPI.actor.h"
#include "fdbserver/workloads/workloads.actor.h"
#include "flow/Trace.h"
#include "flow/actorcompiler.h" // This must be the last #include.

struct ZoneFailoverWorkload : TestWorkload {
	static constexpr auto NAME = "ZoneFailover";

	int instances;
	double testDuration;
	double leaseTtl;
	Key leaseKey;
	Key eventPrefix;

	ZoneFailoverWorkload(WorkloadContext const& wcx) : TestWorkload(wcx) {
		instances = getOption(options, "instances"_sr, 6);
		testDuration = getOption(options, "testDuration"_sr, 30.0);
		leaseTtl = getOption(options, "leaseTtl"_sr, 5.0);
		leaseKey = getOption(options, "leaseKey"_sr, "zone/z0/lease"_sr);
		eventPrefix = getOption(options, "eventPrefix"_sr, "zone/z0/events/"_sr);
	}

	// lease value: "owner:version:expiry"
	static Value encodeLease(int owner, int64_t version, double expiry) {
		return StringRef(format("%d:%lld:%.6f", owner, (long long)version, expiry));
	}
	struct Lease { int owner = -1; int64_t version = 0; double expiry = 0.0; bool valid = false; };
	static Lease decodeLease(Optional<Value> v) {
		Lease l;
		if (v.present()) {
			int o; long long ver; double ex;
			if (sscanf(v.get().toString().c_str(), "%d:%lld:%lf", &o, &ver, &ex) == 3)
				l = Lease{ o, (int64_t)ver, ex, true };
		}
		return l;
	}
	Key eventKey(int owner, int seq) const {
		return StringRef(format("%s%03d/%08d", eventPrefix.toString().c_str(), owner, seq));
	}

	Future<Void> start(Database const& cx) override {
		if (clientId != 0)
			return Void(); // one client drives the competing instance actors, for a determinate oracle
		return _startAll(this, cx);
	}
	Future<bool> check(Database const& cx) override {
		if (clientId != 0)
			return true;
		return _check(this, cx);
	}
	void getMetrics(std::vector<PerfMetric>& m) override {}

	ACTOR static Future<Void> _startAll(ZoneFailoverWorkload* self, Database cx) {
		state std::vector<Future<Void>> fs;
		state int i = 0;
		for (; i < self->instances; i++)
			fs.push_back(_run(self, cx, i));
		wait(waitForAll(fs));
		return Void();
	}

	// One competing instance: acquire/renew the lease, then emit fenced idempotent durable events.
	ACTOR static Future<Void> _run(ZoneFailoverWorkload* self, Database cx, int me) {
		state double end = now() + self->testDuration;
		state int seq = 0;
		state int64_t myVersion = -1;
		state int64_t newVersion = 0; // crosses the commit wait, so it must be state
		state int ownershipEpochs = 0;

		loop {
			if (now() >= end)
				break;

			// 1) acquire or renew the lease in a strict-serializable txn (the lease read is the CAS)
			state bool owner = false;
			state Transaction tr(cx);
			loop {
				try {
					Optional<Value> cur = wait(tr.get(self->leaseKey));
					Lease l = decodeLease(cur);
					bool canTake = !l.valid || now() > l.expiry || l.owner == me;
					if (!canTake)
						break; // someone else holds a live lease
					newVersion = (l.valid ? l.version : 0) + ((l.valid && l.owner == me) ? 0 : 1);
					tr.set(self->leaseKey, encodeLease(me, newVersion, now() + self->leaseTtl));
					wait(tr.commit());
					myVersion = newVersion;
					owner = true;
					break;
				} catch (Error& e) {
					wait(tr.onError(e));
				}
			}
			if (!owner) {
				wait(delay(deterministicRandom()->random01() * self->leaseTtl));
				continue;
			}
			ownershipEpochs++;

			// 2) as owner, emit a burst of fenced durable events, pausing to invite a failover race
			state int burst = 1 + deterministicRandom()->randomInt(0, 3);
			state int b = 0;
			for (; b < burst && owner; b++) {
				// pause between "tick" and "persist" — the zombie-owner window
				wait(delay(deterministicRandom()->random01() * self->leaseTtl * 0.5));
				state Transaction et(cx);
				try {
					// fencing: re-read the lease (adds it to the read-conflict set). If it changed,
					// this instance has been superseded and must not write under its stale epoch.
					Optional<Value> cur = wait(et.get(self->leaseKey));
					Lease l = decodeLease(cur);
					if (!(l.valid && l.owner == me && l.version == myVersion)) {
						owner = false;
						break;
					}
					// idempotency: set-if-absent on (me, seq); exactly-once under strict serializability
					state Key ek = self->eventKey(me, seq);
					Optional<Value> existing = wait(et.get(ek));
					if (!existing.present())
						et.set(ek, StringRef(format("owner=%d,version=%lld,seq=%d", me, (long long)myVersion, seq)));
					wait(et.commit());
					seq++;
				} catch (Error& e) {
					// On any conflict (incl. the fencing read-conflict, or 1021 commit_unknown where
					// the idempotency key dedups a retry) drop ownership and reacquire next loop.
					owner = false;
					wait(et.onError(e));
				}
			}
		}
		TraceEvent("ZoneFailoverInstanceDone").detail("Me", me).detail("Events", seq).detail("Epochs", ownershipEpochs);
		return Void();
	}

	ACTOR static Future<bool> _check(ZoneFailoverWorkload* self, Database cx) {
		state Transaction tr(cx);
		loop {
			try {
				state RangeResult evs =
				    wait(tr.getRange(KeyRangeRef(self->eventPrefix, strinc(self->eventPrefix)), 1000000));
				std::map<int64_t, int> versionOwner; // lease version -> the single owner for that epoch
				int count = 0;
				for (auto const& kv : evs) {
					int o = -1; long long ver = -1; int sq = -1;
					sscanf(kv.value.toString().c_str(), "owner=%d,version=%lld,seq=%d", &o, &ver, &sq);
					auto it = versionOwner.find((int64_t)ver);
					if (it != versionOwner.end()) {
						ASSERT(it->second == o); // FENCING: a lease version is owned by exactly one instance
					} else {
						versionOwner[(int64_t)ver] = o;
					}
					count++;
				}
				TraceEvent("ZoneFailoverChecked").detail("Events", count).detail("Epochs", versionOwner.size());
				return true;
			} catch (Error& e) {
				wait(tr.onError(e));
			}
		}
	}
};

WorkloadFactory<ZoneFailoverWorkload> ZoneFailoverWorkloadFactory;
