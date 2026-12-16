/* SPDX-License-Identifier: Apache-2.0
 * vkr.h - the bytecode a KHR_interactivity graph compiles to, shared by the compiler and the runtime.
 *
 * A program is little-endian uint32 words:
 *   [0] VKR_MAGIC  [1] relation count R  [2] answers (0 = all)  [3] constant count C
 *   [4] the event/onTick relation, or VKR_NONE: with one, the guest is resident (see vkr_runtime.cpp)
 *   R x { parameter count, slot count, goal offset }   relation 0 is the query (no parameters)
 *   C x { kind, a, b }                                  constants (int/float as two words, symbol/bool in a)
 *   symbol text: count, then per symbol { length, bytes padded to 4 }
 *   goal and term words, addressed by offset from word 0
 *
 * Goals: G_SUCCEED | G_FAIL | G_EQ t t | G_NEQ t t | G_CONJ n g g | G_DISJ n g g | G_CALL rel n t*n
 *        | G_ARITH op t t t | G_LOG fmt n t*n | G_SETVAR index t | G_GETVAR index t
 * G_CONJ and G_DISJ give n, the length of their first goal in words, so the second is found without walking it.
 * Terms: T_SLOT i | T_CONST i | T_PAIR t t | T_NIL
 */
#ifndef VKR_H
#define VKR_H
#define VKR_MAGIC 0x33524b56u /* "VKR3" */
#define VKR_NONE 0xffffffffu
#define VKR_HEADER 5
/* The tick hypercall, FlowRV's NETPHYS_TICK: a0 = out buffer, a1 = its length, a2 = in buffer, a3 = its
 * capacity; returns the bytes written into the in buffer, or a negative number to stop. The in buffer holds
 * two doubles: timeSinceStart, timeSinceLastTick. */
#define VKR_TICK 1000
enum { G_SUCCEED = 1,
	G_FAIL,
	G_EQ,
	G_NEQ,
	G_CONJ,
	G_DISJ,
	G_CALL,
	G_ARITH,
	G_LOG,
	G_SETVAR,
	G_GETVAR };
enum { T_SLOT = 1,
	T_CONST,
	T_PAIR,
	T_NIL };
enum { K_INT = 1,
	K_FLOAT,
	K_BOOL,
	K_SYMBOL };
enum { A_ADD = 1,
	A_SUB,
	A_MUL,
	A_LT,
	A_LE,
	A_DIV,
	A_REM,
	A_AND,
	A_OR,
	A_XOR,
	A_LSL,
	A_ASR };
#endif
