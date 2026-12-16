typedef unsigned long u64;
static inline u64 ecall_get(u64 op){
  register u64 r0 asm("a0"); register u64 r7 asm("a7") = op;
  asm volatile("ecall" : "=r"(r0) : "r"(r7) : "memory"); return r0;
}
static inline void ecall_put(u64 op, u64 a0){
  register u64 r0 asm("a0") = a0; register u64 r7 asm("a7") = op;
  asm volatile("ecall" : : "r"(r0), "r"(r7) : "memory");
}
__attribute__((noreturn)) void _start(void){
  u64 s = ecall_get(2);            // seed from host -> loop is runtime, not constant-foldable
  if (!s) s = 1;
  u64 acc = 0;
  for (u64 i = 0; i < 100; i++) {  // pure RV64I: shifts, xor, and, add, branch
    s ^= s << 13; s ^= s >> 7; s ^= s << 17;
    acc += s & 0xff;
  }
  ecall_put(1, acc);               // report
  ecall_put(93, acc);              // exit
  for(;;);
}
