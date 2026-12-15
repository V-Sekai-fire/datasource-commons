/*
 * hidama.h — the stable C ABI for hidama (libhidama).
 *
 * Exported from the Lean core via @[export]. Lets C/C++ hosts embed the store directly and lets
 * other languages bind to it. Opaque handles; all state lives in FoundationDB. Skeleton for M1.
 */
#ifndef HIDAMA_H
#define HIDAMA_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef int32_t hd_status; /* 0 = ok; <0 = error (see hd_err_* ); 1020/1021 surfaced from FDB */

#define HD_OK 0
#define HD_ERR_NOTFOUND (-1)
#define HD_ERR_INTERNAL (-2)           /* a Lean-side IO error crossed the ABI */
#define HD_ERR_CONFLICT (-1020)        /* FDB not_committed — retry */
#define HD_ERR_COMMIT_UNKNOWN (-1021)  /* FDB commit_unknown_result — needs idempotent retry */
/* Any other FDB error surfaces as the negated fdb error code, e.g. -1007, -1031. */

typedef struct hd_db hd_db;     /* a connection to one logical database (a subspace) */
typedef struct hd_txn hd_txn;   /* one FDB transaction (strictly serializable) */

typedef struct { const uint8_t *data; size_t len; } hd_bytes;

/* Lifecycle. cluster_file is the FDB cluster file path; db_prefix selects the logical database. */
hd_status hd_open(const char *cluster_file, hd_bytes db_prefix, hd_db **out);
void      hd_close(hd_db *db);

/* Transactions. A commit is strictly serializable and durable on return. A txn may be
 * reset and reused after commit; hd_txn_close frees it (begin owns, caller closes). */
hd_status hd_txn_begin(hd_db *db, hd_txn **out);
hd_status hd_txn_commit(hd_txn *txn);   /* may return HD_ERR_CONFLICT / HD_ERR_COMMIT_UNKNOWN */
void      hd_txn_reset(hd_txn *txn);
void      hd_txn_close(hd_txn *txn);

/* Record ops within a transaction. Secondary indexes are maintained in the same txn.
 *
 * Ownership of hd_bytes:
 *  - Input hd_bytes (relation/pk/record/index/key/db_prefix) are BORROWED by the call:
 *    the caller owns and frees them; the ABI copies what it needs before returning.
 *  - The hd_bytes written to *out / *out_pk is BORROWED FROM THE TXN: it is owned by
 *    `txn`, stays valid only until the next op / commit / reset / close on that txn,
 *    and the caller must NOT free it (copy it out if it must outlive the next op).
 *    This mirrors FDB's own get-buffer lifetime, so a read loop neither leaks nor
 *    double-frees. */
hd_status hd_put(hd_txn *txn, hd_bytes relation, hd_bytes pk, hd_bytes record);
hd_status hd_get(hd_txn *txn, hd_bytes relation, hd_bytes pk, hd_bytes *out /* borrowed */);
hd_status hd_get_by_index(hd_txn *txn, hd_bytes index, hd_bytes key,
                          hd_bytes *out_pk /* borrowed */);

#ifdef __cplusplus
}
#endif

#endif /* HIDAMA_H */
