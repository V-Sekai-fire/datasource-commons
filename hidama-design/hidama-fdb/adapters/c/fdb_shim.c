/* fdb_shim.c — blocking libfdb_c adapter behind fdb_shim.h (the FDB-shaped Storage port, M1). */
#define FDB_API_VERSION 730
#include <foundationdb/fdb_c.h>

#include "fdb_shim.h"

#include <pthread.h>
#include <stdlib.h>

/* Negative, to stay clear of the non-negative fdb error space fs_err otherwise mirrors. */
#define FS_ERR_ALLOC  (-1)
#define FS_ERR_THREAD (-2)

struct fs_db { FDBDatabase *db; };

/* last_get owns the memory fs_get / fs_get_range hand back borrowed; freed on the next op/commit.
   range_kv/range_n alias into last_get's keyvalue array for the index accessor. */
struct fs_txn { FDBTransaction *tr; FDBFuture *last_get; const FDBKeyValue *range_kv; int range_n; };

static pthread_t fs_net_thread;

static void *fs_run_network(void *arg) {
  (void)arg;
  fdb_run_network();
  return NULL;
}

static void fs_release_pending(fs_txn *txn) {
  if (txn->last_get) {
    fdb_future_destroy(txn->last_get);
    txn->last_get = NULL;
  }
  txn->range_kv = NULL;
  txn->range_n = 0;
}

static fs_err fs_await(FDBFuture *f) {
  fs_err err = fdb_future_block_until_ready(f);
  if (!err) err = fdb_future_get_error(f);
  return err;
}

fs_err fs_init(void) {
  fs_err err = fdb_select_api_version(FDB_API_VERSION);
  if (err) return err;
  err = fdb_setup_network();
  if (err) return err;
  if (pthread_create(&fs_net_thread, NULL, fs_run_network, NULL) != 0) return FS_ERR_THREAD;
  return 0;
}

fs_err fs_open(const char *cluster_file, fs_db **out) {
  FDBDatabase *db = NULL;
  fs_err err = fdb_create_database(cluster_file, &db);
  if (err) return err;
  fs_db *h = (fs_db *)malloc(sizeof(*h));
  if (!h) {
    fdb_database_destroy(db);
    return FS_ERR_ALLOC;
  }
  h->db = db;
  *out = h;
  return 0;
}

void fs_close(fs_db *db) {
  if (!db) return;
  fdb_database_destroy(db->db);
  free(db);
}

fs_err fs_txn_begin(fs_db *db, fs_txn **out) {
  FDBTransaction *tr = NULL;
  fs_err err = fdb_database_create_transaction(db->db, &tr);
  if (err) return err;
  fs_txn *t = (fs_txn *)malloc(sizeof(*t));
  if (!t) {
    fdb_transaction_destroy(tr);
    return FS_ERR_ALLOC;
  }
  t->tr = tr;
  t->last_get = NULL;
  t->range_kv = NULL;
  t->range_n = 0;
  *out = t;
  return 0;
}

fs_err fs_txn_commit(fs_txn *txn) {
  fs_release_pending(txn);
  FDBFuture *f = fdb_transaction_commit(txn->tr);
  fs_err err = fs_await(f);
  fdb_future_destroy(f);
  return err;
}

void fs_txn_reset(fs_txn *txn) {
  fs_release_pending(txn);
  fdb_transaction_reset(txn->tr);
}

void fs_txn_destroy(fs_txn *txn) {
  if (!txn) return;
  fs_release_pending(txn);
  fdb_transaction_destroy(txn->tr);
  free(txn);
}

fs_err fs_get(fs_txn *txn, const uint8_t *key, int klen,
              const uint8_t **val, int *vlen, int *present) {
  fs_release_pending(txn);
  FDBFuture *f = fdb_transaction_get(txn->tr, key, klen, 0);
  fs_err err = fs_await(f);
  if (err) {
    fdb_future_destroy(f);
    return err;
  }
  fdb_bool_t p = 0;
  const uint8_t *v = NULL;
  int vl = 0;
  err = fdb_future_get_value(f, &p, &v, &vl);
  if (err) {
    fdb_future_destroy(f);
    return err;
  }
  txn->last_get = f; /* keeps v alive until the next op */
  *present = (int)p;
  *val = v;
  *vlen = vl;
  return 0;
}

fs_err fs_set(fs_txn *txn, const uint8_t *key, int klen, const uint8_t *val, int vlen) {
  fs_release_pending(txn);
  fdb_transaction_set(txn->tr, key, klen, val, vlen);
  return 0;
}

fs_err fs_clear(fs_txn *txn, const uint8_t *key, int klen) {
  fs_release_pending(txn);
  fdb_transaction_clear(txn->tr, key, klen);
  return 0;
}

fs_err fs_atomic_add(fs_txn *txn, const uint8_t *key, int klen, const uint8_t *delta, int dlen) {
  fs_release_pending(txn);
  fdb_transaction_atomic_op(txn->tr, key, klen, delta, dlen, FDB_MUTATION_TYPE_ADD);
  return 0;
}

fs_err fs_get_range(fs_txn *txn, const uint8_t *begin, int blen,
                    const uint8_t *end, int elen, int limit,
                    int *out_count, int *out_more) {
  fs_release_pending(txn);
  /* Half-open [begin, end): firstGreaterOrEqual on both selectors (or_equal=0, offset=1).
     Streaming-mode call kept on ONE line (check_surface): mode WANT_ALL, snapshot=0, reverse=0. */
  FDBFuture *f = fdb_transaction_get_range(txn->tr, begin, blen, 0, 1, end, elen, 0, 1, limit, 0, FDB_STREAMING_MODE_WANT_ALL, 0, 0, 0);
  fs_err err = fs_await(f);
  if (err) { fdb_future_destroy(f); return err; }
  fdb_bool_t more = 0;
  const FDBKeyValue *kv = NULL;
  int n = 0;
  err = fdb_future_get_keyvalue_array(f, &kv, &n, &more);
  if (err) { fdb_future_destroy(f); return err; }
  txn->last_get = f; /* keeps the key/value bytes alive until the next op */
  txn->range_kv = kv;
  txn->range_n = n;
  *out_count = n;
  *out_more = (int)more;
  return 0;
}

void fs_range_kv(fs_txn *txn, int i, const uint8_t **key, int *klen,
                 const uint8_t **val, int *vlen) {
  const FDBKeyValue *e = &txn->range_kv[i];
  *key = e->key;
  *klen = e->key_length;
  *val = e->value;
  *vlen = e->value_length;
}
