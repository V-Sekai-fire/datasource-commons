// Force-included by build-wasm.sh before Slang's C++ prelude: wasm32 clang names a _Float16 limit but has no
// _Float16, so the prelude must take its software half path. float.h's guard keeps the limit from coming back.
#define __STDC_WANT_IEC_60559_TYPES_EXT__
#include <float.h>
#undef FLT16_MIN
