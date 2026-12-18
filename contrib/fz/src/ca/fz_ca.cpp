// SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee
// SPDX-License-Identifier: MIT
// The session CA on OpenSSL (libcrypto), aligned to the crypto library FoundationDB already links. The
// same C API as before; callers (guest/ca, the Lean FFI tests, fz_quic) are unchanged. Determinism under
// the Flow simulator comes from flow's bindDeterministicRandomToOpenssl() (which routes RAND_bytes to the
// deterministic generator) plus the explicit notBefore/notAfter stamped here, never the wall clock.
#include "fz_ca.h"

#include <openssl/bn.h>
#include <openssl/core_names.h>
#include <openssl/ec.h>
#include <openssl/err.h>
#include <openssl/evp.h>
#include <openssl/kdf.h>
#include <openssl/obj_mac.h>
#include <openssl/param_build.h>
#include <openssl/params.h>
#include <openssl/pem.h>
#include <openssl/rand.h>
#include <openssl/x509.h>
#include <openssl/x509v3.h>

#include <stdio.h>
#include <string.h>
#include <time.h>

struct fz_ca {
	EVP_PKEY *key;
	const char *subject;
	const char *suffix;
	char root_pem[4096];
};

struct fz_key {
	EVP_PKEY *key;
};

namespace {

const char *kRootCommonName = "fabric zone session root";
const char *kOfflineCommonName = "fabric zone offline root";

// RFC 9180 DHKEM(P-256, HKDF-SHA256): suite_id is "KEM" || I2OSP(0x0010, 2), and the P-256 order.
const uint8_t kHpkeVersion[] = { 'H', 'P', 'K', 'E', '-', 'v', '1' };
const uint8_t kSuiteId[] = { 'K', 'E', 'M', 0x00, 0x10 };
const uint8_t kP256Order[32] = { 0xff, 0xff, 0xff, 0xff, 0x00, 0x00, 0x00, 0x00, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
	0xff, 0xbc, 0xe6, 0xfa, 0xad, 0xa7, 0x17, 0x9e, 0x84, 0xf3, 0xb9, 0xca, 0xc2, 0xfc, 0x63, 0x25, 0x51 };

size_t append(uint8_t *r_out, size_t p_at, const void *p_bytes, size_t p_count) {
	memcpy(r_out + p_at, p_bytes, p_count);
	return p_at + p_count;
}

bool hkdf(int p_mode, const uint8_t *p_key, size_t p_key_len, const uint8_t *p_salt, size_t p_salt_len,
		const uint8_t *p_info, size_t p_info_len, uint8_t *r_out, size_t p_out_len) {
	EVP_KDF *kdf = EVP_KDF_fetch(nullptr, "HKDF", nullptr);
	if (kdf == nullptr) {
		return false;
	}
	EVP_KDF_CTX *context = EVP_KDF_CTX_new(kdf);
	EVP_KDF_free(kdf);
	if (context == nullptr) {
		return false;
	}
	char digest[] = "SHA256";
	OSSL_PARAM params[5];
	size_t at = 0;
	params[at++] = OSSL_PARAM_construct_int(OSSL_KDF_PARAM_MODE, &p_mode);
	params[at++] = OSSL_PARAM_construct_utf8_string(OSSL_KDF_PARAM_DIGEST, digest, 0);
	params[at++] = OSSL_PARAM_construct_octet_string(OSSL_KDF_PARAM_KEY, const_cast<uint8_t *>(p_key), p_key_len);
	if (p_mode == EVP_KDF_HKDF_MODE_EXTRACT_ONLY) {
		// RFC 9180 extracts with an empty salt. OpenSSL rejects a null salt pointer, and its no-salt default
		// (an all-zero block) gives the same PRK as an empty salt, so the parameter is simply omitted.
		if (p_salt != nullptr) {
			params[at++] = OSSL_PARAM_construct_octet_string(OSSL_KDF_PARAM_SALT, const_cast<uint8_t *>(p_salt), p_salt_len);
		}
	} else {
		params[at++] = OSSL_PARAM_construct_octet_string(OSSL_KDF_PARAM_INFO, const_cast<uint8_t *>(p_info), p_info_len);
	}
	params[at] = OSSL_PARAM_construct_end();
	bool ok = EVP_KDF_derive(context, r_out, p_out_len, params) > 0;
	EVP_KDF_CTX_free(context);
	return ok;
}

bool hkdf_extract(const uint8_t *p_ikm, size_t p_ikm_len, uint8_t r_prk[32]) {
	return hkdf(EVP_KDF_HKDF_MODE_EXTRACT_ONLY, p_ikm, p_ikm_len, nullptr, 0, nullptr, 0, r_prk, 32);
}

bool hkdf_expand(const uint8_t p_prk[32], const uint8_t *p_info, size_t p_info_len, uint8_t *r_out, size_t p_len) {
	return hkdf(EVP_KDF_HKDF_MODE_EXPAND_ONLY, p_prk, 32, nullptr, 0, p_info, p_info_len, r_out, p_len);
}

// RFC 9180 section 7.1.3 DeriveKeyPair for P-256: rejection sampling over LabeledExpand candidates. The byte
// layout here is fixed by the RFC, so an OpenSSL build and the prior mbedTLS build derive the same scalar.
bool derive_p256_scalar(const uint8_t *p_ikm, size_t p_ikm_len, uint8_t r_sk[32]) {
	static const uint8_t kDkpPrk[] = { 'd', 'k', 'p', '_', 'p', 'r', 'k' };
	static const uint8_t kCandidate[] = { 'c', 'a', 'n', 'd', 'i', 'd', 'a', 't', 'e' };
	uint8_t labeled_ikm[sizeof kHpkeVersion + sizeof kSuiteId + sizeof kDkpPrk + FZ_SEED_BYTES];
	size_t n = append(labeled_ikm, 0, kHpkeVersion, sizeof kHpkeVersion);
	n = append(labeled_ikm, n, kSuiteId, sizeof kSuiteId);
	n = append(labeled_ikm, n, kDkpPrk, sizeof kDkpPrk);
	n = append(labeled_ikm, n, p_ikm, p_ikm_len);
	uint8_t prk[32];
	bool found = false;
	if (hkdf_extract(labeled_ikm, n, prk)) {
		const uint8_t length[2] = { 0x00, 32 };
		uint8_t info[sizeof length + sizeof kHpkeVersion + sizeof kSuiteId + sizeof kCandidate + 1];
		size_t m = append(info, 0, length, sizeof length);
		m = append(info, m, kHpkeVersion, sizeof kHpkeVersion);
		m = append(info, m, kSuiteId, sizeof kSuiteId);
		m = append(info, m, kCandidate, sizeof kCandidate);
		for (int counter = 0; counter <= 255 && !found; ++counter) {
			info[m] = uint8_t(counter);
			if (!hkdf_expand(prk, info, m + 1, r_sk, 32)) {
				break;
			}
			bool zero = true;
			for (int i = 0; i < 32; ++i) {
				zero = zero && r_sk[i] == 0;
			}
			found = !zero && memcmp(r_sk, kP256Order, 32) < 0;
		}
	}
	OPENSSL_cleanse(labeled_ikm, sizeof labeled_ikm);
	OPENSSL_cleanse(prk, sizeof prk);
	return found;
}

// A P-256 EVP_PKEY from a 32-byte scalar: set the private scalar, derive the public point sk*G, assemble both
// through the provider so the key signs and exports like a generated one.
EVP_PKEY *key_from_scalar(const uint8_t p_scalar[32]) {
	EC_GROUP *group = EC_GROUP_new_by_curve_name(NID_X9_62_prime256v1);
	BIGNUM *scalar = BN_bin2bn(p_scalar, 32, nullptr);
	EC_POINT *point = group != nullptr ? EC_POINT_new(group) : nullptr;
	EVP_PKEY *key = nullptr;
	uint8_t encoded[65];
	size_t encoded_len = 0;
	if (group != nullptr && scalar != nullptr && point != nullptr &&
			EC_POINT_mul(group, point, scalar, nullptr, nullptr, nullptr) == 1) {
		encoded_len = EC_POINT_point2oct(group, point, POINT_CONVERSION_UNCOMPRESSED, encoded, sizeof encoded, nullptr);
	}
	if (encoded_len == sizeof encoded) {
		OSSL_PARAM_BLD *builder = OSSL_PARAM_BLD_new();
		OSSL_PARAM *params = nullptr;
		if (builder != nullptr &&
				OSSL_PARAM_BLD_push_utf8_string(builder, OSSL_PKEY_PARAM_GROUP_NAME, SN_X9_62_prime256v1, 0) == 1 &&
				OSSL_PARAM_BLD_push_BN(builder, OSSL_PKEY_PARAM_PRIV_KEY, scalar) == 1 &&
				OSSL_PARAM_BLD_push_octet_string(builder, OSSL_PKEY_PARAM_PUB_KEY, encoded, encoded_len) == 1 &&
				(params = OSSL_PARAM_BLD_to_param(builder)) != nullptr) {
			EVP_PKEY_CTX *context = EVP_PKEY_CTX_new_from_name(nullptr, "EC", nullptr);
			if (context != nullptr && EVP_PKEY_fromdata_init(context) == 1) {
				EVP_PKEY_fromdata(context, &key, EVP_PKEY_KEYPAIR, params);
			}
			EVP_PKEY_CTX_free(context);
		}
		OSSL_PARAM_free(params);
		OSSL_PARAM_BLD_free(builder);
	}
	BN_clear_free(scalar);
	EC_POINT_free(point);
	EC_GROUP_free(group);
	return key;
}

EVP_PKEY *key_generate() {
	EVP_PKEY_CTX *context = EVP_PKEY_CTX_new_id(EVP_PKEY_EC, nullptr);
	EVP_PKEY *key = nullptr;
	if (context != nullptr && EVP_PKEY_keygen_init(context) == 1 &&
			EVP_PKEY_CTX_set_ec_paramgen_curve_nid(context, NID_X9_62_prime256v1) == 1) {
		EVP_PKEY_keygen(context, &key);
	}
	EVP_PKEY_CTX_free(context);
	return key;
}

// A 15-byte positive serial, high bit clear and non-zero, the shape the prior CA produced.
bool set_serial(X509 *p_cert) {
	unsigned char serial[16];
	if (RAND_bytes(serial, sizeof serial) != 1) {
		return false;
	}
	serial[0] = (serial[0] & 0x7f) | 0x01;
	BIGNUM *big = BN_bin2bn(serial, sizeof serial, nullptr);
	ASN1_INTEGER *asn1 = big != nullptr ? BN_to_ASN1_INTEGER(big, nullptr) : nullptr;
	bool ok = asn1 != nullptr && X509_set_serialNumber(p_cert, asn1) == 1;
	ASN1_INTEGER_free(asn1);
	BN_free(big);
	return ok;
}

bool set_validity(X509 *p_cert, int64_t p_not_before, int64_t p_seconds) {
	ASN1_TIME *from = ASN1_TIME_set(nullptr, time_t(p_not_before));
	ASN1_TIME *to = ASN1_TIME_set(nullptr, time_t(p_not_before + p_seconds));
	bool ok = from != nullptr && to != nullptr && X509_set1_notBefore(p_cert, from) == 1 &&
			X509_set1_notAfter(p_cert, to) == 1;
	ASN1_TIME_free(from);
	ASN1_TIME_free(to);
	return ok;
}

bool set_common_name(X509_NAME *p_name, const char *p_common_name) {
	return X509_NAME_add_entry_by_txt(p_name, "CN", MBSTRING_ASC,
			       reinterpret_cast<const unsigned char *>(p_common_name), -1, -1, 0) == 1;
}

bool add_extension(X509 *p_cert, X509V3_CTX *p_context, int p_nid, const char *p_value) {
	X509_EXTENSION *extension = X509V3_EXT_conf_nid(nullptr, p_context, p_nid, p_value);
	if (extension == nullptr) {
		return false;
	}
	bool ok = X509_add_ext(p_cert, extension, -1) == 1;
	X509_EXTENSION_free(extension);
	return ok;
}

int cert_to_pem(X509 *p_cert, char *r_out, size_t p_capacity) {
	BIO *bio = BIO_new(BIO_s_mem());
	if (bio == nullptr) {
		return FZ_ERR_CRYPTO;
	}
	int result = FZ_ERR_CRYPTO;
	if (PEM_write_bio_X509(bio, p_cert) == 1) {
		char *data = nullptr;
		long length = BIO_get_mem_data(bio, &data);
		if (length < 0 || size_t(length) + 1 > p_capacity) {
			result = FZ_ERR_BUFFER;
		} else {
			memcpy(r_out, data, size_t(length));
			r_out[length] = '\0';
			result = int(length);
		}
	}
	BIO_free(bio);
	return result;
}

bool label_char(char p_c) {
	return (p_c >= 'a' && p_c <= 'z') || (p_c >= '0' && p_c <= '9') || p_c == '-';
}

// One DNS label of lowercase letters, digits and inner hyphens, then exactly p_suffix.
bool name_allowed(const char *p_name, const char *p_suffix) {
	if (p_name == nullptr) {
		return false;
	}
	size_t n = strlen(p_name);
	size_t suffix = strlen(p_suffix);
	if (n <= suffix || strcmp(p_name + n - suffix, p_suffix) != 0) {
		return false;
	}
	size_t label = n - suffix;
	if (label > 63 || p_name[0] == '-' || p_name[label - 1] == '-') {
		return false;
	}
	for (size_t i = 0; i < label; ++i) {
		if (!label_char(p_name[i])) {
			return false;
		}
	}
	return true;
}

fz_ca *new_ca(EVP_PKEY *p_key, const char *p_common_name, const char *p_suffix, int64_t p_not_before,
		int64_t p_seconds) {
	if (p_key == nullptr) {
		return nullptr;
	}
	fz_ca *ca = new fz_ca;
	memset(ca->root_pem, 0, sizeof ca->root_pem);
	ca->key = p_key;
	ca->suffix = p_suffix;
	ca->subject = p_common_name;
	X509 *cert = X509_new();
	bool ok = cert != nullptr && X509_set_version(cert, X509_VERSION_3) == 1 && set_serial(cert) &&
			set_validity(cert, p_not_before, p_seconds) && X509_set_pubkey(cert, p_key) == 1 &&
			set_common_name(X509_get_subject_name(cert), p_common_name) &&
			X509_set_issuer_name(cert, X509_get_subject_name(cert)) == 1;
	if (ok) {
		X509V3_CTX context;
		X509V3_set_ctx(&context, cert, cert, nullptr, nullptr, 0);
		ok = add_extension(cert, &context, NID_basic_constraints, "critical,CA:TRUE,pathlen:0") &&
				add_extension(cert, &context, NID_key_usage, "critical,keyCertSign,cRLSign") &&
				add_extension(cert, &context, NID_subject_key_identifier, "hash") &&
				X509_sign(cert, p_key, EVP_sha256()) > 0 && cert_to_pem(cert, ca->root_pem, sizeof ca->root_pem) > 0;
	}
	X509_free(cert);
	if (!ok) {
		fz_ca_free(ca);
		return nullptr;
	}
	return ca;
}

} // namespace

extern "C" int fz_crypto_init(void) {
	return OPENSSL_init_crypto(0, nullptr) == 1 ? 0 : FZ_ERR_CRYPTO;
}

extern "C" int fz_name_allowed(const char *p_name) {
	return name_allowed(p_name, FZ_NAME_SUFFIX) ? 1 : 0;
}

extern "C" fz_ca *fz_ca_new(int64_t p_not_before, int64_t p_seconds) {
	return new_ca(key_generate(), kRootCommonName, FZ_NAME_SUFFIX, p_not_before, p_seconds);
}

extern "C" fz_ca *fz_ca_new_seeded(const unsigned char *p_seed, size_t p_seed_len, int64_t p_not_before,
		int64_t p_seconds) {
	if (p_seed == nullptr || p_seed_len != FZ_SEED_BYTES) {
		return nullptr;
	}
	uint8_t scalar[32];
	EVP_PKEY *key = nullptr;
	if (derive_p256_scalar(p_seed, p_seed_len, scalar)) {
		key = key_from_scalar(scalar);
	}
	OPENSSL_cleanse(scalar, sizeof scalar);
	if (key == nullptr) {
		return nullptr;
	}
	return new_ca(key, kOfflineCommonName, FZ_FDB_NAME_SUFFIX, p_not_before, p_seconds);
}

extern "C" void fz_ca_free(fz_ca *p_ca) {
	if (p_ca == nullptr) {
		return;
	}
	EVP_PKEY_free(p_ca->key);
	delete p_ca;
}

extern "C" int fz_ca_root_pem(const fz_ca *p_ca, char *r_out, size_t p_capacity) {
	size_t n = strlen(p_ca->root_pem);
	if (n + 1 > p_capacity) {
		return FZ_ERR_BUFFER;
	}
	memcpy(r_out, p_ca->root_pem, n + 1);
	return int(n);
}

// The root's public point, uncompressed, in lowercase hex (the RFC 9180 test vectors' form).
extern "C" int fz_ca_root_public_hex(const fz_ca *p_ca, char *r_out, size_t p_capacity) {
	uint8_t point[65];
	size_t length = 0;
	if (EVP_PKEY_get_octet_string_param(p_ca->key, OSSL_PKEY_PARAM_PUB_KEY, point, sizeof point, &length) != 1) {
		return FZ_ERR_CRYPTO;
	}
	if (length * 2 + 1 > p_capacity) {
		return FZ_ERR_BUFFER;
	}
	for (size_t i = 0; i < length; ++i) {
		snprintf(r_out + 2 * i, 3, "%02x", point[i]);
	}
	return int(length * 2);
}

// The root key is never handed out; unlike the prior PSA non-exportable key this is a policy of this CA, so
// the call always refuses rather than reporting a provider status.
extern "C" int fz_ca_export_root_key(const fz_ca *p_ca) {
	(void)p_ca;
	return FZ_ERR_CRYPTO;
}

extern "C" int fz_ca_issue(fz_ca *p_ca, const char *p_csr_pem, const char *p_name, int64_t p_not_before,
		int64_t p_seconds, char *r_out, size_t p_capacity) {
	if (!name_allowed(p_name, p_ca->suffix)) {
		return FZ_ERR_NAME;
	}
	if (p_seconds <= 0 || p_seconds > FZ_MAX_SECONDS) {
		return FZ_ERR_TTL;
	}
	BIO *bio = BIO_new_mem_buf(p_csr_pem, -1);
	X509_REQ *request = bio != nullptr ? PEM_read_bio_X509_REQ(bio, nullptr, nullptr, nullptr) : nullptr;
	BIO_free(bio);
	if (request == nullptr) {
		return FZ_ERR_CSR;
	}
	EVP_PKEY *request_key = X509_REQ_get_pubkey(request);
	if (request_key == nullptr || X509_REQ_verify(request, request_key) != 1) {
		EVP_PKEY_free(request_key);
		X509_REQ_free(request);
		return FZ_ERR_CSR_SIGNATURE;
	}
	char dns[160];
	snprintf(dns, sizeof dns, "DNS:%s", p_name);
	X509 *cert = X509_new();
	int result = FZ_ERR_CRYPTO;
	bool ok = cert != nullptr && X509_set_version(cert, X509_VERSION_3) == 1 && set_serial(cert) &&
			set_validity(cert, p_not_before, p_seconds) && X509_set_pubkey(cert, request_key) == 1 &&
			set_common_name(X509_get_subject_name(cert), p_name) &&
			set_common_name(X509_get_issuer_name(cert), p_ca->subject);
	if (ok) {
		X509V3_CTX context;
		X509V3_set_ctx(&context, cert, cert, nullptr, nullptr, 0);
		ok = add_extension(cert, &context, NID_basic_constraints, "critical,CA:FALSE") &&
				add_extension(cert, &context, NID_key_usage, "critical,digitalSignature") &&
				add_extension(cert, &context, NID_subject_key_identifier, "hash") &&
				add_extension(cert, &context, NID_authority_key_identifier, "keyid") &&
				add_extension(cert, &context, NID_subject_alt_name, dns) && X509_sign(cert, p_ca->key, EVP_sha256()) > 0;
		if (ok) {
			result = cert_to_pem(cert, r_out, p_capacity);
		}
	}
	X509_free(cert);
	EVP_PKEY_free(request_key);
	X509_REQ_free(request);
	return result;
}

extern "C" fz_key *fz_key_new(void) {
	EVP_PKEY *generated = key_generate();
	if (generated == nullptr) {
		return nullptr;
	}
	fz_key *key = new fz_key;
	key->key = generated;
	return key;
}

extern "C" void fz_key_free(fz_key *p_key) {
	if (p_key == nullptr) {
		return;
	}
	EVP_PKEY_free(p_key->key);
	delete p_key;
}

extern "C" int fz_key_csr_pem(fz_key *p_key, const char *p_name, char *r_out, size_t p_capacity) {
	X509_REQ *request = X509_REQ_new();
	int result = FZ_ERR_CRYPTO;
	bool ok = request != nullptr && X509_REQ_set_version(request, X509_REQ_VERSION_1) == 1 &&
			set_common_name(X509_REQ_get_subject_name(request), p_name) &&
			X509_REQ_set_pubkey(request, p_key->key) == 1 && X509_REQ_sign(request, p_key->key, EVP_sha256()) > 0;
	if (ok) {
		BIO *bio = BIO_new(BIO_s_mem());
		if (bio != nullptr && PEM_write_bio_X509_REQ(bio, request) == 1) {
			char *data = nullptr;
			long length = BIO_get_mem_data(bio, &data);
			if (length >= 0 && size_t(length) + 1 <= p_capacity) {
				memcpy(r_out, data, size_t(length));
				r_out[length] = '\0';
				result = int(length);
			} else {
				result = FZ_ERR_BUFFER;
			}
		}
		BIO_free(bio);
	}
	X509_REQ_free(request);
	return result;
}

extern "C" int fz_key_pem(fz_key *p_key, char *r_out, size_t p_capacity) {
	BIO *bio = BIO_new(BIO_s_mem());
	if (bio == nullptr) {
		return FZ_ERR_CRYPTO;
	}
	int result = FZ_ERR_CRYPTO;
	if (PEM_write_bio_PrivateKey(bio, p_key->key, nullptr, nullptr, 0, nullptr, nullptr) == 1) {
		char *data = nullptr;
		long length = BIO_get_mem_data(bio, &data);
		if (length >= 0 && size_t(length) + 1 <= p_capacity) {
			memcpy(r_out, data, size_t(length));
			r_out[length] = '\0';
			result = int(length);
		} else {
			result = FZ_ERR_BUFFER;
		}
	}
	BIO_free(bio);
	return result;
}

// 0 when p_cert_pem chains to p_root_pem, names p_expected_name and is valid at p_now; else FZ_BAD_* bits.
// p_now is fed to the verifier as the check time (X509_VERIFY_PARAM_set_time), so validity is judged against
// the caller's clock, never the host wall clock -- the simulator passes its logical time.
extern "C" int fz_verify(const char *p_root_pem, const char *p_cert_pem, const char *p_expected_name, int64_t p_now) {
	BIO *root_bio = BIO_new_mem_buf(p_root_pem, -1);
	BIO *cert_bio = BIO_new_mem_buf(p_cert_pem, -1);
	X509 *root = root_bio != nullptr ? PEM_read_bio_X509(root_bio, nullptr, nullptr, nullptr) : nullptr;
	X509 *cert = cert_bio != nullptr ? PEM_read_bio_X509(cert_bio, nullptr, nullptr, nullptr) : nullptr;
	BIO_free(root_bio);
	BIO_free(cert_bio);
	int result = 0;
	X509_STORE *store = X509_STORE_new();
	X509_STORE_CTX *context = X509_STORE_CTX_new();
	if (root == nullptr || cert == nullptr || store == nullptr || context == nullptr ||
			X509_STORE_add_cert(store, root) != 1) {
		result = FZ_BAD_PARSE;
	} else {
		X509_STORE_set_flags(store, X509_V_FLAG_USE_CHECK_TIME);
		X509_VERIFY_PARAM_set_time(X509_STORE_get0_param(store), time_t(p_now));
		if (X509_STORE_CTX_init(context, store, cert, nullptr) != 1) {
			result = FZ_BAD_PARSE;
		} else {
			int verified = X509_verify_cert(context);
			int error = X509_STORE_CTX_get_error(context);
			if (verified != 1) {
				if (error == X509_V_ERR_CERT_HAS_EXPIRED) {
					result |= FZ_EXPIRED;
				} else if (error == X509_V_ERR_CERT_NOT_YET_VALID) {
					result |= FZ_NOT_YET_VALID;
				} else {
					result |= FZ_BAD_CHAIN;
				}
			}
			if (X509_check_host(cert, p_expected_name, strlen(p_expected_name), 0, nullptr) != 1) {
				result |= FZ_BAD_NAME;
			}
		}
	}
	X509_STORE_CTX_free(context);
	X509_STORE_free(store);
	X509_free(cert);
	X509_free(root);
	return result;
}
