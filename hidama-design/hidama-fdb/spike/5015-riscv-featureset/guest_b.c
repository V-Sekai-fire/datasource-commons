/*
 * RFD66606-5015 workload B — BIT-PERFECT PHYSICS (MuJoCo-like), double-precision rigid-body tick.
 *
 * Extends 5009's zone_guest: integrate under gravity, the FMA-prone `a*b - c*d` rotation, a divide,
 * a cross-term accumulate, PLUS a quaternion normalise (det_sqrt, no libm). ~20000 steps. Reports
 * a trajectory sample every 1000 steps so the hash covers the whole run, not just the final value.
 *
 * The determinism stressor is `a*b - c*d`: -ffp-contract may fuse it into one FMA (one rounding)
 * in emitted/host code while a non-contracting build does two roundings. This is the hardware-float
 * client path (MuJoCo-style): deterministic *if the FP contraction is pinned*.
 */
#include "guest_common.h"
#ifndef STEPS
#define STEPS 20000
#endif

void _start(void) {
	double px = 1.0, py = 2.0, pz = 3.0;
	double vx = 0.1, vy = -0.2, vz = 0.05;
	const double dt = 1.0 / 60.0, g = -9.81;
	const double c = 0.9998476951563913, s = 0.017452406437283512; /* cos/sin(1deg) */
	double angle = 0.0;
	/* a unit quaternion we renormalise each step (exercises det_sqrt / fsqrt.d) */
	double qw = 1.0, qx = 0.0, qy = 0.0, qz = 0.0;

	for (int i = 0; i < STEPS; i++) {
		vy += g * dt;
		px += vx * dt;
		py += vy * dt;
		pz += vz * dt;
		double nx = px * c - pz * s;   /* the a*b - c*d FMA-contraction divergence point */
		double nz = px * s + pz * c;
		px = nx; pz = nz;
		angle += 0.017453292519943295;
		double e = (py * pz - vx * vz) / (1.0 + (double)(i & 1023) * 1e-3); /* divide + cross term */
		px += e * 1e-6;
		/* integrate a tiny rotation into the quaternion, then renormalise */
		qw += -0.5 * (qx * 0.01);
		qx +=  0.5 * (qw * 0.01);
		qy +=  0.5 * (qz * 0.013);
		qz += -0.5 * (qy * 0.013);
		double n2 = qw*qw + qx*qx + qy*qy + qz*qz;
		double inv = 1.0 / det_sqrt(n2);
		qw *= inv; qx *= inv; qy *= inv; qz *= inv;
		if ((i % 1000) == 0) {
			ecall_report(d2b(px + py * 1000.0 + pz * 1.0e6 + vy * 1.0e3 + angle));
			ecall_report(d2b(qw * 7.0 + qx * 11.0 + qy * 13.0 + qz * 17.0));
		}
	}
	ecall_report(d2b(px + py * 1000.0 + pz * 1.0e6 + vy * 1.0e3 + angle));
	ecall_report(d2b(qw));
	ecall_exit();
	__builtin_unreachable();
}
