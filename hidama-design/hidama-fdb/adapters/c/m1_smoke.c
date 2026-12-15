/*
 * m1_smoke.c — the M1 smoke / statelessness gate, driving the hidama.h C ABI.
 *
 * Two SEPARATE OS processes over one throwaway cluster (see m1_smoke.sh): process A
 * `hd_open`s, writes a tuple AND its secondary-index entry in ONE transaction, then
 * exits; process B `hd_open`s and reads both back. Because the layer is stateless
 * (all state in FDB), B serves with A long gone — the kill-A-still-serves property.
 */
#include "hidama.h"
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static hd_bytes B(const char *s) { hd_bytes b; b.data = (const uint8_t *)s; b.len = strlen(s); return b; }

static const char *PFX   = "m1smoke/";      /* selects the logical database (subspace) */
static const char *REL   = "player";        /* primary relation */
static const char *IDX   = "player.byName"; /* secondary index, itself a relation */
static const char *PK    = "p0001";
static const char *TUPLE = "p0001|alice|42";
static const char *IKEY  = "alice";

static int do_write(const char *cl) {
  hd_db *db; if (hd_open(cl, B(PFX), &db) != HD_OK) { fprintf(stderr, "A: open failed\n"); return 2; }
  hd_txn *t; if (hd_txn_begin(db, &t) != HD_OK) { fprintf(stderr, "A: begin failed\n"); return 2; }
  hd_put(t, B(REL), B(PK), B(TUPLE));  /* tuple */
  hd_put(t, B(IDX), B(IKEY), B(PK));   /* its index entry, same txn */
  hd_status c = hd_txn_commit(t);
  hd_txn_close(t); hd_close(db);
  if (c != HD_OK) { fprintf(stderr, "A: commit=%d\n", c); return 2; }
  printf("A[pid %d]: wrote tuple + index entry in ONE txn, committed; exiting\n", (int)getpid());
  return 0;
}

static int do_read(const char *cl, const char *who) {
  hd_db *db; if (hd_open(cl, B(PFX), &db) != HD_OK) { fprintf(stderr, "%s: open failed\n", who); return 2; }
  hd_txn *t; if (hd_txn_begin(db, &t) != HD_OK) { fprintf(stderr, "%s: begin failed\n", who); return 2; }
  /* The hd_get buffer is borrowed from the txn and only valid until the next op, so
   * copy the tuple out before the index lookup (the documented ABI contract). */
  hd_bytes v = {0, 0}, pk = {0, 0};
  char tuple[128]; size_t tlen = 0;
  hd_status g = hd_get(t, B(REL), B(PK), &v);
  if (g == HD_OK && v.len < sizeof(tuple)) { tlen = v.len; memcpy(tuple, v.data, tlen); }
  int tuple_ok = (g == HD_OK && tlen == strlen(TUPLE) && memcmp(tuple, TUPLE, tlen) == 0);
  hd_status gi = hd_get_by_index(t, B(IDX), B(IKEY), &pk);
  int idx_ok = (gi == HD_OK && pk.len == strlen(PK) && memcmp(pk.data, PK, pk.len) == 0);
  int ok = tuple_ok && idx_ok;
  printf("%s[pid %d]: tuple=\"%.*s\" index->pk=\"%.*s\" => %s\n", who, (int)getpid(),
         (int)tlen, tuple, (int)pk.len, (const char *)pk.data, ok ? "PASS" : "FAIL");
  hd_txn_close(t); hd_close(db);
  return ok ? 0 : 1;
}

int main(int argc, char **argv) {
  if (argc < 3) { fprintf(stderr, "usage: %s write|read <cluster-file> [label]\n", argv[0]); return 2; }
  if (strcmp(argv[1], "write") == 0) return do_write(argv[2]);
  if (strcmp(argv[1], "read")  == 0) return do_read(argv[2], argc > 3 ? argv[3] : "B");
  fprintf(stderr, "unknown mode: %s\n", argv[1]);
  return 2;
}
