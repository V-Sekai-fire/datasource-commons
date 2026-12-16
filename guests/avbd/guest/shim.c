#include <lean/lean.h>
#include <string.h>
static inline long ecall_tick(const void* out, unsigned long outLen, void* in, unsigned long cap) {
  register long a0 asm("a0") = (long)out; register long a1 asm("a1") = outLen;
  register long a2 asm("a2") = (long)in; register long a3 asm("a3") = cap; register long a7 asm("a7") = 1000;
  asm volatile("ecall" : "+r"(a0) : "r"(a1), "r"(a2), "r"(a3), "r"(a7) : "memory");
  return a0;
}
LEAN_EXPORT lean_obj_res netphys_tick(b_lean_obj_arg out, size_t cap, lean_obj_arg w) {
  lean_object* in = lean_alloc_sarray(1, 0, cap);
  long n = ecall_tick(lean_sarray_cptr(out), lean_sarray_size(out), lean_sarray_cptr(in), cap);
  if (n < 0) n = 0;
  lean_sarray_set_size(in, (size_t)n);
  return lean_io_result_mk_ok(in);
}
void lean_initialize_runtime_module(void);
void lean_io_mark_end_initialization(void);
lean_object* initialize_Cube_Guest(uint8_t builtin);
lean_object* cube_guest_run(lean_object* unit, lean_object* w);
int main(void) {
  lean_initialize_runtime_module();
  lean_set_panic_messages(false);
  lean_object* r = initialize_Cube_Guest(1);
  if (lean_io_result_is_error(r)) return 1;
  lean_dec_ref(r);
  lean_io_mark_end_initialization();
  r = cube_guest_run(lean_box(0), lean_io_mk_world());
  return lean_io_result_is_ok(r) ? 0 : 1;
}
