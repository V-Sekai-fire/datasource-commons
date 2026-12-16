typedef unsigned long u64;
static inline void ecall2(u64 op, u64 a0, u64 a1){
  register u64 r0 asm("a0")=a0; register u64 r1 asm("a1")=a1; register u64 r7 asm("a7")=op;
  asm volatile("ecall" : : "r"(r0),"r"(r1),"r"(r7) : "memory");
}
static inline void ecall1(u64 op, u64 a0){
  register u64 r0 asm("a0")=a0; register u64 r7 asm("a7")=op;
  asm volatile("ecall" : : "r"(r0),"r"(r7) : "memory");
}
static inline u64 ecall_get(u64 op, u64 a0){
  register u64 r0 asm("a0")=a0; register u64 r7 asm("a7")=op;
  asm volatile("ecall" : "+r"(r0) : "r"(r7) : "memory"); return r0;
}
__attribute__((noreturn)) void _start(void){
  for (u64 i = 0; i < 16; i++) ecall2(20, i, (i<<1)+i+1);  // set(i, 3i+1)
  ecall1(21, 0);                                            // commit
  u64 acc = 0;
  for (u64 i = 0; i < 16; i++) acc += ecall_get(22, i);     // get(i), sum (real FDB reads)
  ecall1(1, acc);                                           // report
  ecall1(93, acc);                                          // exit
  for(;;);
}
