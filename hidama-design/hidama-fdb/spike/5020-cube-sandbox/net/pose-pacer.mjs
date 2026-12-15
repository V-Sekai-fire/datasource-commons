// When the page sends its held cubes' poses: at most once per rendered frame and once per tick, and
// only the pose the frame drew. A slow frame sends one pose, never a burst of copies that would queue in
// the browser ahead of the requests.

const LONGEST_FRAME_SECONDS = 0.1; // a stall owes no backlog

export class PosePacer {
	constructor(tickSeconds) {
		this.tickSeconds = tickSeconds;
		this.owedSeconds = 0;
	}

	// Call once per frame with its length; true when this frame sends.
	due(frameSeconds) {
		this.owedSeconds += Math.min(frameSeconds, LONGEST_FRAME_SECONDS);
		if (this.owedSeconds < this.tickSeconds) return false;
		this.owedSeconds %= this.tickSeconds;
		return true;
	}
}
