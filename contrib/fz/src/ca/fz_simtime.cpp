// SPDX-License-Identifier: MIT
// In-simulator determinism: pin a FIXED logical clock for the QUIC handshake's certificate-validity check,
// so cert notBefore/notAfter is still verified but reproducibly, not against the wall clock. Call
// fz_set_fixed_time() once before the handshake and mint certs whose window brackets that value; fz_quic's
// OpenSSL verifier reads it through fz_fixed_time_get() (X509_VERIFY_PARAM_set_time). The real Net2 server
// never calls fz_set_fixed_time(), so it keeps the wall clock.
#include <cstdint>

static int64_t g_fixed_time = 0;
static int g_fixed_set = 0;

extern "C" void fz_set_fixed_time(int64_t p_when) {
	g_fixed_time = p_when;
	g_fixed_set = 1;
}

// Returns non-zero when a fixed time is in effect, writing it to r_when; zero means use the wall clock.
extern "C" int fz_fixed_time_get(int64_t *r_when) {
	if (r_when != nullptr) {
		*r_when = g_fixed_time;
	}
	return g_fixed_set;
}
