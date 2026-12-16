// Timers a test advances by hand, so no test sleeps. advance() runs every timer that falls due, in order.

export class ManualTimers {
	constructor() { this.nowMs = 0; this.pending = new Map(); this.nextId = 1; }
	setTimeout(callback, delayMs) { const id = this.nextId++; this.pending.set(id, { at: this.nowMs + delayMs, callback }); return id; }
	clearTimeout(id) { this.pending.delete(id); }
	now() { return this.nowMs; }
	advance(deltaMs) {
		const until = this.nowMs + deltaMs;
		for (;;) {
			const due = [...this.pending].filter(([, timer]) => timer.at <= until).sort((a, b) => a[1].at - b[1].at)[0];
			if (!due) break;
			this.pending.delete(due[0]);
			this.nowMs = due[1].at;
			due[1].callback();
		}
		this.nowMs = until;
	}
}
