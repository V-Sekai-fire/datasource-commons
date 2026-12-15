// MuJoCo trace for the differential suite: mjc_trace <start> <ticks> <substeps per 1/64 s> <trace out> [timeconst].
// Start rows: "px py pz qw qx qy qz vx vy vz wx wy wz" as integers scaled by 1e9 (world frame, Y up). Trace rows:
// "tick cube px py pz qw qx qy qz" after every tick.
#include <mujoco/mujoco.h>
#include <stdio.h>
#include <stdlib.h>

int main(int argc, char** argv) {
	if (argc < 5) return 2;
	const int ticks = atoi(argv[2]), substeps = atoi(argv[3]);
	const char* timeconst = argc > 5 ? argv[5] : "0.005";
	static double row[4096][13];
	int count = 0;
	FILE* in = fopen(argv[1], "r");
	long long v[13];
	while (count < 4096 && fscanf(in, "%lld %lld %lld %lld %lld %lld %lld %lld %lld %lld %lld %lld %lld", v, v + 1, v + 2, v + 3, v + 4,
	                               v + 5, v + 6, v + 7, v + 8, v + 9, v + 10, v + 11, v + 12) == 13) {
		for (int j = 0; j < 13; j++) row[count][j] = v[j] / 1e9;
		count++;
	}
	fclose(in);
	size_t cap = 4096 + (size_t)count * 400;
	char* xml = malloc(cap);
	int n = snprintf(xml, cap,
	                 "<mujoco><option timestep='%.17g' gravity='0 -9.81 0' integrator='implicitfast' cone='elliptic'/>"
	                 "<size memory='256M'/><default><geom friction='1 0.005 0.0001' condim='3' solref='%s 1'/></default>"
	                 "<worldbody><geom type='box' size='20 0.1 20' pos='0 -0.1 0'/>",
	                 1.0 / 64.0 / substeps, timeconst);
	for (int i = 0; i < count; i++)
		n += snprintf(xml + n, cap - n, "<body pos='%.9f %.9f %.9f' quat='%.9f %.9f %.9f %.9f'><freejoint/>"
		              "<geom type='box' size='0.1 0.1 0.1' mass='4'/></body>",
		              row[i][0], row[i][1], row[i][2], row[i][3], row[i][4], row[i][5], row[i][6]);
	snprintf(xml + n, cap - n, "</worldbody></mujoco>");
	char error[1000];
	mjSpec* spec = mj_parseXMLString(xml, NULL, error, sizeof error);
	if (!spec) { fprintf(stderr, "%s\n", error); return 1; }
	mjModel* m = mj_compile(spec, NULL);
	mjData* d = mj_makeData(m);
	for (int i = 0; i < count; i++) {
		// A free joint's angular velocity is in the body frame: rotate the world one by the inverse rotation.
		double inverse[4], local[3];
		mju_negQuat(inverse, row[i] + 3);
		mju_rotVecQuat(local, row[i] + 10, inverse);
		for (int j = 0; j < 3; j++) { d->qvel[6 * i + j] = row[i][7 + j]; d->qvel[6 * i + 3 + j] = local[j]; }
	}
	FILE* out = fopen(argv[4], "w");
	for (int t = 1; t <= ticks; t++) {
		for (int s = 0; s < substeps; s++) mj_step(m, d);
		for (int i = 0; i < count; i++) {
			const double* q = d->qpos + 7 * i;
			fprintf(out, "%d %d %.6f %.6f %.6f %.6f %.6f %.6f %.6f\n", t, i, q[0], q[1], q[2], q[3], q[4], q[5], q[6]);
		}
	}
	fclose(out);
	return 0;
}
