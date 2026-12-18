// SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>
// SPDX-License-Identifier: MIT
// The spike-5023 clang-LTO AOT baseline, compiled as its own TU for the side-by-side benchmark.
// aot5023.h is 5023's committed generated_aot.h (the Futamura source-emit output), used here only
// as the AOT comparison point — the asmjit JIT is the subject of this spike.
#define AOT_GENERATED_IMPL
#include "aot5023.h"
