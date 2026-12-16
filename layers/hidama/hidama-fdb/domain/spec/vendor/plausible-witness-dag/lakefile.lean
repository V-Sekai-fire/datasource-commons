import Lake
open Lake DSL

package «plausible-witness-dag» where
  -- Pure Lean library; no native build steps.

-- plausible is vendored in-tree (git subtree at ../plausible, ref v4.34.0) so a sandboxed
-- offline build resolves it without a network fetch.
require plausible from "../plausible"

@[default_target] lean_lib PlausibleWitnessDag where
  globs := #[.one `PlausibleWitnessDag, .submodules `PlausibleWitnessDag]

lean_exe «plausible-witness-dag-sample» where
  root := `PlausibleWitnessDag.Examples
