// MuJoCo oracle: steps a dumped start state of 0.2 m cubes (Y-up, mass 4, friction 1, gravity 9.81) and writes the
// end poses in the same format. mjc_oracle <start dump> <ticks> <substeps per 1/64 s tick> <out> [solref timeconst]
#include <mujoco/mujoco.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static double now_ms(void) {
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return t.tv_sec * 1e3 + t.tv_nsec / 1e6;
}

int main(int argc, char** argv) {
	if (argc < 5) return 2;
	const int ticks = atoi(argv[2]), substeps = atoi(argv[3]);
	const char* timeconst = argc > 5 ? argv[5] : "0.02";
	// MJC_CONDIM, MJC_IMPRATIO, MJC_NOSLIP: how hard the oracle's friction is (MuJoCo's defaults let stacks creep).
	const char* condim = getenv("MJC_CONDIM") ? getenv("MJC_CONDIM") : "3";
	const char* impratio = getenv("MJC_IMPRATIO") ? getenv("MJC_IMPRATIO") : "1";
	const char* noslip = getenv("MJC_NOSLIP") ? getenv("MJC_NOSLIP") : "0";
	double pose[16384][7];
	int count = 0;
	FILE* in = fopen(argv[1], "r");
	char line[512];
	while (fgets(line, sizeof line, in) && strncmp(line, "end", 3) != 0) {
		int i;
		double* p = pose[count];
		if (sscanf(line, "%d %lf %lf %lf %lf %lf %lf %lf", &i, p, p + 1, p + 2, p + 3, p + 4, p + 5, p + 6) == 8) count++;
	}
	fclose(in);
	size_t cap = 4096 + (size_t)count * 400;
	char* xml = malloc(cap);
	int n = snprintf(xml, cap,
	                 "<mujoco><option timestep='%.17g' gravity='0 -9.81 0' integrator='implicitfast' cone='elliptic' impratio='%s' noslip_iterations='%s'/>"
	                 "<size memory='512M'/><default><geom friction='1 0.005 0.0001' condim='%s' solref='%s 1'/></default>"
	                 "<worldbody><geom type='box' size='20 0.1 20' pos='0 -0.1 0'/>",
	                 1.0 / 64.0 / substeps, impratio, noslip, condim, timeconst);
	for (int i = 0; i < count; i++)
		n += snprintf(xml + n, cap - n, "<body pos='%.9f %.9f %.9f' quat='%.9f %.9f %.9f %.9f'><freejoint/>"
		              "<geom type='box' size='0.1 0.1 0.1' mass='4'/></body>",
		              pose[i][0], pose[i][1], pose[i][2], pose[i][3], pose[i][4], pose[i][5], pose[i][6]);
	snprintf(xml + n, cap - n, "</worldbody></mujoco>");
	char error[1000];
	mjSpec* spec = mj_parseXMLString(xml, NULL, error, sizeof error);
	if (!spec) { fprintf(stderr, "%s\n", error); return 1; }
	mjModel* m = mj_compile(spec, NULL);
	if (!m) { fprintf(stderr, "compile failed\n"); return 1; }
	mjData* d = mj_makeData(m);
	double total = 0, worst = 0;
	for (int t = 0; t < ticks; t++) {
		const double start = now_ms();
		for (int s = 0; s < substeps; s++) mj_step(m, d);
		const double ms = now_ms() - start;
		total += ms;
		if (ms > worst) worst = ms;
	}
	FILE* out = fopen(argv[4], "w");
	for (int i = 0; i < count; i++) {
		const double* q = d->qpos + 7 * i;
		fprintf(out, "%d %.9f %.9f %.9f %.9f %.9f %.9f %.9f\n", i, q[0], q[1], q[2], q[3], q[4], q[5], q[6]);
	}
	fclose(out);
	printf("{\"engine\":\"mujoco-%s\",\"cubes\":%d,\"substeps\":%d,\"ms_mean\":%.4f,\"ms_max\":%.4f,\"ncon\":%d}\n", mj_versionString(),
	       count, substeps, total / ticks, worst, d->ncon);
	return 0;
}
