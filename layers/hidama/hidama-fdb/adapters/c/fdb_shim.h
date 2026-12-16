/*
 * fdb_shim.h — thin C over libfdb_c, called from Lean via @[extern] (C into Lean).
 *
 * The FDB-shaped Storage port's production adapter. Blocking wrappers first; futures/parallelism
 * added as the efficiency work lands. FDB API version 730 (7.3). Skeleton for M1.
 */
#ifndef FDB_SHIM_H
#define FDB_SHIM_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef int32_t fs_err; /* mirrors fdb error codes; 0 = ok */

/* Process-wide: select API version, set up the network, run the network thread. */
fs_err fs_init(void);

typedef struct fs_db fs_db;
typedef struct fs_txn fs_txn;

fs_err fs_open(const char *cluster_file, fs_db **out);
void   fs_close(fs_db *db);

fs_err fs_txn_begin(fs_db *db, fs_txn **out);
fs_err fs_txn_commit(fs_txn *txn);
void   fs_txn_reset(fs_txn *txn);
void   fs_txn_destroy(fs_txn *txn);

/* get returns a borrowed pointer valid until the next op / commit on this txn. */
fs_err fs_get(fs_txn *txn, const uint8_t *key, int klen,
              const uint8_t **val, int *vlen, int *present);
fs_err fs_set(fs_txn *txn, const uint8_t *key, int klen, const uint8_t *val, int vlen);
fs_err fs_clear(fs_txn *txn, const uint8_t *key, int klen);

/* atomic_add: server-side conflict-free mutation (hot aggregates). */
fs_err fs_atomic_add(fs_txn *txn, const uint8_t *key, int klen, const uint8_t *delta, int dlen);

/*
 * get_range over the half-open key interval [begin, end). The resulting key/value
 * array is borrowed (owned by the txn's pending future) and stays valid until the
 * next op / commit on this txn; read it out immediately via fs_range_kv. out_more
 * is 1 when FDB truncated the batch (5 s / 10 MB envelope) — the caller must then
 * resume from the last key. No snapshot read, no GRV cache (strict serializability).
 */
fs_err fs_get_range(fs_txn *txn, const uint8_t *begin, int blen,
                    const uint8_t *end, int elen, int limit,
                    int *out_count, int *out_more);

/* Index accessor into the last fs_get_range result; keeps FDBKeyValue out of this ABI. */
void fs_range_kv(fs_txn *txn, int i, const uint8_t **key, int *klen,
                 const uint8_t **val, int *vlen);

#ifdef __cplusplus
}
#endif

#endif /* FDB_SHIM_H */
