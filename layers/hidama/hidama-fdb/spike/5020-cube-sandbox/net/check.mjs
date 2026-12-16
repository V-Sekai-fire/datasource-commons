// The harness the client suites share: every test runs, so one red test never hides another, and the
// process exits non-zero when any test failed.

export function suite(title) {
	const tests = [];
	return {
		test(name, body) { tests.push({ name, body }); },
		async run() {
			const failures = [];
			for (const { name, body } of tests) {
				try {
					await body();
					console.log("  ok:", name);
				} catch (error) {
					failures.push(name);
					console.log("  FAIL:", name, "\n       ", String(error?.message ?? error).split("\n")[0]);
				}
			}
			if (failures.length) {
				console.log(`\n${title}: ${failures.length} FAILED:\n  - ${failures.join("\n  - ")}`);
				process.exit(1);
			}
			console.log(`\n${title}: ALL ${tests.length} TESTS PASSED`);
		},
	};
}
