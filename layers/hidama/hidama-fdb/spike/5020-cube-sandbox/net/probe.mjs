// The page's read-only probe, globalThis.cubeSandbox, for tests and the lab's per-island counts. It never
// changes the page: islandAuthority() is each island's heartbeat report (net/authority-gaps.mjs) and
// freezeMeter() each island's corrections (net/blend.mjs), both fresh copies that survive JSON.

export function cubeSandboxProbe({ authorityGaps, meter, now }) {
	return Object.freeze({
		islandAuthority: () => authorityGaps.report(now()),
		freezeMeter: () => meter.report(),
	});
}
