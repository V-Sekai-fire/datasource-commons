// The page's holds on cubes, each kept until the authority has let it go. netphysd keeps a hold until a
// RELEASE commits, and GRAB, RELEASE and their replies are single datagrams, so a lost reply, a lost
// RELEASE or a dropped session would leave a cube hanging. Holds sends RELEASE in each of those cases;
// if every RELEASE is lost, only a hold lease on the authority can free the cube.
//
// A reply names only its gid, and the transport pairs it with the oldest open request, so after a lost
// datagram, or a reply later than REPLY_TIMEOUT_MS, the action it names can be wrong. The cube's state
// decides instead: any COMMITTED confirms an open grab, a GRAB reply that is not COMMITTED takes that
// back, and every grab the page lets go of is released, since the authority may hold it all the same.
// A grab tells its caller what Holds decided, so a WebMCP grab reports what the page shows.

import { Op, Outcome, outcomeName } from "./entity-packet.mjs";
import { REPLY_TIMEOUT_MS } from "./transport.mjs";

export const RELEASE_RETRIES = 3;
export const RELEASE_RETRY_MS = 500;
// A grab the page let go of is remembered this long, so a COMMITTED that arrives later is still released.
export const ABANDONED_GRAB_MS = 10000;

const Hold = Object.freeze({ grabbing: "grabbing", holding: "holding", releasing: "releasing", orphaned: "orphaned" });
// What a grab tells its caller besides the reply outcomes: no reply came in time or the session dropped,
// or the page let go before the authority answered.
const NO_REPLY = "NO_REPLY";
const RELEASED = "RELEASED";
const keyOf = (zone, gid) => `${zone >>> 0}:${gid >>> 0}`;

export class Holds {
	/**
	 * send(action, zone, gid) writes one request; onGrabLost(zone, gid) tells the page a grab did not
	 * take, so it lets the cube go on screen.
	 */
	constructor({ send, onGrabLost = () => {}, timers = globalThis, now = () => performance.now() }) {
		this.send = send;
		this.onGrabLost = onGrabLost;
		this.timers = timers;
		this.now = now;
		this.cubes = new Map(); // cube key -> { zone, gid, state, timer, retriesLeft, deciders }
		this.abandoned = new Map(); // gid -> [{ zone, atMs }]: grabs the page let go of
		this.online = false;
	}

	// Resolves with what Holds decided: COMMITTED, the outcome it let the grab go with, NO_REPLY or RELEASED.
	grab(zone, gid) {
		const cube = this.track(zone, gid);
		this.stopTimer(cube);
		cube.state = Hold.grabbing;
		this.send(Op.GRAB, zone, gid);
		cube.timer = this.timers.setTimeout(() => { cube.timer = null; this.letGo(cube, NO_REPLY); }, REPLY_TIMEOUT_MS);
		return new Promise((resolve) => cube.deciders.push(resolve));
	}

	release(zone, gid) {
		const cube = this.cubes.get(keyOf(zone, gid));
		switch (cube?.state) {
			case Hold.grabbing:
			case Hold.holding:
				this.startRelease(cube);
				break;
			default: // already releasing, orphaned until the session is back, or not held
				break;
		}
	}

	onReply({ outcome, gid, zone, action }) {
		if (zone === undefined) {
			this.lateReply(outcome, gid);
			return;
		}
		const cube = this.cubes.get(keyOf(zone, gid));
		switch (cube?.state) {
			case Hold.grabbing:
				if (outcome === Outcome.COMMITTED) this.confirmGrab(cube);
				else if (action === Op.GRAB) this.letGo(cube, outcomeName(outcome));
				break; // a RELEASE answered otherwise is an older one: the grab's own reply or timeout decides
			case Hold.holding: // a GRAB reply after the confirming COMMITTED: that COMMITTED was not the grab's
				if (action === Op.GRAB && outcome !== Outcome.COMMITTED) this.letGo(cube, outcomeName(outcome));
				break;
			case Hold.releasing:
				if (action === Op.RELEASE) this.releaseAnswered(cube, outcome);
				break;
			case undefined: // the page no longer wants this cube
				if (action === Op.GRAB && outcome === Outcome.COMMITTED) this.startRelease(this.track(zone, gid));
				break;
			default: // orphaned: the RELEASE waits for the session
				break;
		}
	}

	// The session dropped: nothing can be sent, and every hold waits for the next session to release it.
	sessionLost() {
		this.online = false;
		for (const cube of this.cubes.values()) {
			this.stopTimer(cube);
			this.decide(cube, NO_REPLY);
			cube.state = Hold.orphaned;
		}
	}

	sessionUp() {
		this.online = true;
		for (const cube of [...this.cubes.values()]) {
			if (cube.state === Hold.orphaned) this.startRelease(cube);
		}
	}

	// The page is going away (pagehide): one RELEASE for every cube, with no retries to wait for.
	releaseAll() {
		for (const cube of this.cubes.values()) {
			this.stopTimer(cube);
			this.decide(cube, RELEASED);
			this.send(Op.RELEASE, cube.zone, cube.gid);
		}
		this.cubes.clear();
	}

	track(zone, gid) {
		const key = keyOf(zone, gid);
		let cube = this.cubes.get(key);
		if (!cube) {
			cube = { zone, gid, state: null, timer: null, retriesLeft: 0, deciders: [] };
			this.cubes.set(key, cube);
		}
		return cube;
	}

	forget(cube) {
		this.stopTimer(cube);
		this.cubes.delete(keyOf(cube.zone, cube.gid));
	}

	stopTimer(cube) {
		if (cube.timer !== null) this.timers.clearTimeout(cube.timer);
		cube.timer = null;
	}

	// Tell every caller still waiting on this cube's grab; once told, a caller is not told again.
	decide(cube, outcome) {
		for (const resolve of cube.deciders) resolve(outcome);
		cube.deciders = [];
	}

	confirmGrab(cube) {
		this.stopTimer(cube);
		cube.state = Hold.holding;
		this.decide(cube, outcomeName(Outcome.COMMITTED));
	}

	// The page lets go of a grab, whatever the reply said: release it, and remember it so a COMMITTED that
	// arrives later is released too.
	letGo(cube, outcome) {
		this.decide(cube, outcome);
		this.abandoned.set(cube.gid, [...this.abandonedGrabs(cube.gid), { zone: cube.zone, atMs: this.now() }]);
		this.onGrabLost(cube.zone, cube.gid);
		this.startRelease(cube);
	}

	// The grabs of `gid` let go of in the last ABANDONED_GRAB_MS.
	abandonedGrabs(gid) {
		const recent = (this.abandoned.get(gid) ?? []).filter((grab) => this.now() - grab.atMs <= ABANDONED_GRAB_MS);
		if (recent.length) this.abandoned.set(gid, recent); else this.abandoned.delete(gid);
		return recent;
	}

	releaseAnswered(cube, outcome) {
		switch (outcome) {
			case Outcome.COMMITTED:
			case Outcome.DENIED: // not held by this player any more: nothing left to release
				this.forget(cube);
				break;
			default: // CONFLICT or ERR: the hold is still there
				this.stopTimer(cube);
				this.retryRelease(cube);
				break;
		}
	}

	// A reply that outlived its request names no island: a late COMMITTED may be one of the grabs the page
	// let go of, so release each of those not already on its way.
	lateReply(outcome, gid) {
		if (outcome !== Outcome.COMMITTED) return;
		const abandoned = this.abandonedGrabs(gid);
		this.abandoned.delete(gid);
		for (const { zone } of abandoned) {
			const cube = this.track(zone, gid);
			if (cube.state === null) this.startRelease(cube);
		}
	}

	startRelease(cube) {
		this.stopTimer(cube);
		this.decide(cube, RELEASED); // the page let go before the authority answered the grab
		if (!this.online) {
			cube.state = Hold.orphaned;
			return;
		}
		cube.state = Hold.releasing;
		cube.retriesLeft = RELEASE_RETRIES;
		this.sendRelease(cube);
	}

	retryRelease(cube) {
		if (cube.retriesLeft === 0) {
			this.forget(cube); // only a hold lease on the authority can free the cube now
			return;
		}
		cube.retriesLeft--;
		this.sendRelease(cube);
	}

	sendRelease(cube) {
		this.send(Op.RELEASE, cube.zone, cube.gid);
		cube.timer = this.timers.setTimeout(() => { cube.timer = null; this.retryRelease(cube); }, RELEASE_RETRY_MS);
	}
}
