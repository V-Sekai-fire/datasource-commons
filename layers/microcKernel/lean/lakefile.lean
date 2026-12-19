import Lake
open Lake DSL

-- Kernels written in Trust-Lean MicroC with a lane index, a barrier and shared arrays, defined by evalKernel and
-- printed to Slang (SPIR-V, the GPU) and to work-item-loop C (GuestRV and the CPU). Same Trust-Lean pin as the
-- morton layer (V-Sekai-fire/trust-lean main at 39a6c26, Lean v4.34.1).
package «microc-kernel» where

require TrustLean from git
  "https://github.com/V-Sekai-fire/trust-lean.git" @ "39a6c2672d2b32ad3acce34b3126ab6593d3cc93"

@[default_target]
lean_lib «MicroCKernel» where

lean_lib «GuestRV» where

lean_exe «microc_kernel_emit» where
  root := `Emit

lean_exe «guestrv_emit» where
  root := `GuestRVEmit
