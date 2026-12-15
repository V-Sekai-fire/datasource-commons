/*
 * glue.c — Lean runtime glue over the fdb_shim C ABI (C into Lean via @[extern]).
 *
 * Maps the shim's out-param / error-code style onto Lean values: opaque db/txn
 * pointers travel as boxed USize handles, fetched values come back as owned
 * ByteArrays. Covers the whole Storage port: open/close, begin/commit/reset/
 * destroy, get/set/clear/atomicAdd/getRange.
 *
 * Borrow convention (the carried caveat, now fixed). Every key/value argument is
 * declared `@&` on the Lean side, so Lean KEEPS ownership and decrements the
 * ByteArray itself once it dies in Lean scope. These functions therefore take
 * `b_lean_obj_arg` (borrowed) and must NOT lean_dec them — doing so would be a
 * double-free. This is what makes the adapter safe to call in a tight loop: the
 * caller reuses one ByteArray across many commits with no per-call leak and no
 * over-decrement. The IO world token `w` is unused (passthrough).
 */
#include <lean/lean.h>
#include <string.h>
#include "fdb_shim.h"

/* Pack an error word and an opaque handle into a Lean `UInt32 x USize`. */
static lean_object *mk_err_handle(uint32_t err, size_t handle) {
  lean_object *p = lean_alloc_ctor(0, 2, 0);
  lean_ctor_set(p, 0, lean_box_uint32(err));
  lean_ctor_set(p, 1, lean_box_usize(handle));
  return p;
}

/* Copy raw bytes into a fresh owned Lean ByteArray. */
static lean_object *mk_bytearray(const uint8_t *p, size_t n) {
  lean_object *ba = lean_alloc_sarray(1, n, n);
  if (n) memcpy(lean_sarray_cptr(ba), p, n);
  return ba;
}

/* fsInit : IO UInt32 */
LEAN_EXPORT lean_obj_res l_fs_init(lean_obj_arg w) {
  (void)w;
  uint32_t e = (uint32_t)fs_init();
  return lean_io_result_mk_ok(lean_box_uint32(e));
}

/* fsOpen : @&String -> IO (UInt32 x USize) */
LEAN_EXPORT lean_obj_res l_fs_open(b_lean_obj_arg cluster_file, lean_obj_arg w) {
  (void)w;
  fs_db *db = NULL;
  uint32_t e = (uint32_t)fs_open(lean_string_cstr(cluster_file), &db);
  return lean_io_result_mk_ok(mk_err_handle(e, (size_t)db));
}

/* fsClose : USize -> IO Unit */
LEAN_EXPORT lean_obj_res l_fs_close(size_t dbh, lean_obj_arg w) {
  (void)w;
  fs_close((fs_db *)dbh);
  return lean_io_result_mk_ok(lean_box(0));
}

/* fsTxnBegin : USize -> IO (UInt32 x USize) */
LEAN_EXPORT lean_obj_res l_fs_txn_begin(size_t dbh, lean_obj_arg w) {
  (void)w;
  fs_txn *txn = NULL;
  uint32_t e = (uint32_t)fs_txn_begin((fs_db *)dbh, &txn);
  return lean_io_result_mk_ok(mk_err_handle(e, (size_t)txn));
}

/* fsTxnCommit : USize -> IO UInt32 */
LEAN_EXPORT lean_obj_res l_fs_txn_commit(size_t txnh, lean_obj_arg w) {
  (void)w;
  uint32_t e = (uint32_t)fs_txn_commit((fs_txn *)txnh);
  return lean_io_result_mk_ok(lean_box_uint32(e));
}

/* fsTxnReset : USize -> IO Unit (fresh read version on the next read) */
LEAN_EXPORT lean_obj_res l_fs_txn_reset(size_t txnh, lean_obj_arg w) {
  (void)w;
  fs_txn_reset((fs_txn *)txnh);
  return lean_io_result_mk_ok(lean_box(0));
}

/* fsTxnDestroy : USize -> IO Unit */
LEAN_EXPORT lean_obj_res l_fs_txn_destroy(size_t txnh, lean_obj_arg w) {
  (void)w;
  fs_txn_destroy((fs_txn *)txnh);
  return lean_io_result_mk_ok(lean_box(0));
}

/* fsSet : USize -> @&ByteArray -> @&ByteArray -> IO UInt32 */
LEAN_EXPORT lean_obj_res l_fs_set(size_t txnh, b_lean_obj_arg key,
                                  b_lean_obj_arg val, lean_obj_arg w) {
  (void)w;
  uint32_t e = (uint32_t)fs_set((fs_txn *)txnh,
      lean_sarray_cptr(key), (int)lean_sarray_size(key),
      lean_sarray_cptr(val), (int)lean_sarray_size(val));
  return lean_io_result_mk_ok(lean_box_uint32(e));
}

/* fsClear : USize -> @&ByteArray -> IO UInt32 */
LEAN_EXPORT lean_obj_res l_fs_clear(size_t txnh, b_lean_obj_arg key, lean_obj_arg w) {
  (void)w;
  uint32_t e = (uint32_t)fs_clear((fs_txn *)txnh,
      lean_sarray_cptr(key), (int)lean_sarray_size(key));
  return lean_io_result_mk_ok(lean_box_uint32(e));
}

/* fsAtomicAdd : USize -> @&ByteArray -> @&ByteArray -> IO UInt32 */
LEAN_EXPORT lean_obj_res l_fs_atomic_add(size_t txnh, b_lean_obj_arg key,
                                         b_lean_obj_arg delta, lean_obj_arg w) {
  (void)w;
  uint32_t e = (uint32_t)fs_atomic_add((fs_txn *)txnh,
      lean_sarray_cptr(key), (int)lean_sarray_size(key),
      lean_sarray_cptr(delta), (int)lean_sarray_size(delta));
  return lean_io_result_mk_ok(lean_box_uint32(e));
}

/* fsGet : USize -> @&ByteArray -> IO (UInt32 x UInt32 x ByteArray) = (err, present, value) */
LEAN_EXPORT lean_obj_res l_fs_get(size_t txnh, b_lean_obj_arg key, lean_obj_arg w) {
  (void)w;
  const uint8_t *val = NULL;
  int vlen = 0, present = 0;
  uint32_t e = (uint32_t)fs_get((fs_txn *)txnh,
      lean_sarray_cptr(key), (int)lean_sarray_size(key), &val, &vlen, &present);
  /* Copy the borrowed value into an owned ByteArray before the next txn op frees it. */
  size_t n = (e == 0 && present) ? (size_t)vlen : 0;
  lean_object *ba = mk_bytearray(val, n);
  lean_object *inner = lean_alloc_ctor(0, 2, 0); /* (present, value) */
  lean_ctor_set(inner, 0, lean_box_uint32((uint32_t)present));
  lean_ctor_set(inner, 1, ba);
  lean_object *outer = lean_alloc_ctor(0, 2, 0); /* (err, (present, value)) */
  lean_ctor_set(outer, 0, lean_box_uint32(e));
  lean_ctor_set(outer, 1, inner);
  return lean_io_result_mk_ok(outer);
}

/*
 * fsGetRange : USize -> @&ByteArray -> @&ByteArray -> UInt32
 *   -> IO (UInt32 x UInt32 x Array (ByteArray x ByteArray)) = (err, more, pairs)
 * Copies the whole borrowed keyvalue array out into owned Lean ByteArrays.
 */
LEAN_EXPORT lean_obj_res l_fs_get_range(size_t txnh, b_lean_obj_arg begin,
                                        b_lean_obj_arg end, uint32_t limit,
                                        lean_obj_arg w) {
  (void)w;
  int count = 0, more = 0;
  uint32_t e = (uint32_t)fs_get_range((fs_txn *)txnh,
      lean_sarray_cptr(begin), (int)lean_sarray_size(begin),
      lean_sarray_cptr(end), (int)lean_sarray_size(end), (int)limit,
      &count, &more);
  size_t n = (e == 0) ? (size_t)count : 0;
  lean_object *arr = lean_alloc_array(n, n);
  for (size_t i = 0; i < n; i++) {
    const uint8_t *k = NULL, *v = NULL;
    int klen = 0, vlen = 0;
    fs_range_kv((fs_txn *)txnh, (int)i, &k, &klen, &v, &vlen);
    lean_object *pair = lean_alloc_ctor(0, 2, 0); /* (key, value) */
    lean_ctor_set(pair, 0, mk_bytearray(k, (size_t)klen));
    lean_ctor_set(pair, 1, mk_bytearray(v, (size_t)vlen));
    lean_array_set_core(arr, i, pair);
  }
  lean_object *inner = lean_alloc_ctor(0, 2, 0); /* (more, pairs) */
  lean_ctor_set(inner, 0, lean_box_uint32((uint32_t)more));
  lean_ctor_set(inner, 1, arr);
  lean_object *outer = lean_alloc_ctor(0, 2, 0); /* (err, (more, pairs)) */
  lean_ctor_set(outer, 0, lean_box_uint32(e));
  lean_ctor_set(outer, 1, inner);
  return lean_io_result_mk_ok(outer);
}
