import Lake
import Lean
open Lake DSL System Lean

/-
  FFI build for the FDB-shaped Storage port: compiles the repo's C shim and the
  Lean-runtime glue, links the real libfdb_c, and builds the adapter lib + gate exes.
-/

/-- Read an env var at lakefile-elaboration time (i.e. `lake` config), with a fallback. -/
elab "envOr " name:str " else " dflt:str : term => do
  let v := (← IO.getEnv name.getString).getD dflt.getString
  return mkStrLit v

/-
  libfdb_c is a build-time knob so CI / the Nix flake can parameterize it instead of
  the baked dev path:
    HIDAMA_LIBFDB_C — absolute path to libfdb_c.so   (fallback: the dev path below)
    HIDAMA_INCLUDE  — dir holding foundationdb/fdb_c.h (fallback: the dev path below)
  The .so is named by absolute path (Lean's bundled lld does not search distro lib
  dirs); the rpath is derived from its directory so the loader finds it at run time.
  Note: Lake reads these when it (re)elaborates the lakefile and caches the result in
  .lake/lakefile.olean; a fresh checkout (CI / the Nix flake) picks the env up as
  intended, but to change it in an existing tree, delete .lake/lakefile.olean first.
-/
def libfdbSo : String :=
  envOr "HIDAMA_LIBFDB_C" else "/home/fire/fdb-fork/hdr/usr/lib/libfdb_c.so"

def libfdbDir : String :=
  ((FilePath.mk libfdbSo).parent.getD (FilePath.mk "/")).toString

def fdbIncludeDir : String :=
  envOr "HIDAMA_INCLUDE" else "/home/fire/fdb-fork/hdr/usr/include"

package «hidama-fdb-adapter» where
  moreLinkArgs := #[
    libfdbSo,
    "-Wl,-rpath," ++ libfdbDir,
    "-lpthread", "-ldl", "-lm"
  ]

-- The committed shim lives at <repo>/adapters/c, three levels up from this package dir.
def shimDirOf (pkg : NPackage n) : FilePath := pkg.dir / ".." / ".." / ".." / "c"

-- Compile the shared C shim against the real FDB header (system cc, not leanc).
target fdb_shim.o pkg : FilePath := do
  let oFile := pkg.buildDir / "ffi" / "fdb_shim.o"
  let srcJob ← inputTextFile <| shimDirOf pkg / "fdb_shim.c"
  buildO oFile srcJob #["-I", fdbIncludeDir, "-I", (shimDirOf pkg).toString]
    #["-fPIC", "-O2"] "cc"

-- Compile the Lean-runtime glue (needs both lean.h and the shim header).
target fdb_glue.o pkg : FilePath := do
  let oFile := pkg.buildDir / "ffi" / "fdb_glue.o"
  let srcJob ← inputTextFile <| pkg.dir / "ffi" / "glue.c"
  buildO oFile srcJob
    #["-I", (← getLeanIncludeDir).toString, "-I", fdbIncludeDir, "-I", (shimDirOf pkg).toString]
    #["-fPIC", "-O2"] "cc"

-- Compile the C ABI wrapper (hidama.h implemented over the Lean `@[export]` core).
-- Needs lean.h (lean_object marshalling) and the committed hidama.h.
target hidama.o pkg : FilePath := do
  let oFile := pkg.buildDir / "ffi" / "hidama.o"
  let srcJob ← inputTextFile <| shimDirOf pkg / "hidama.c"
  buildO oFile srcJob
    #["-I", (← getLeanIncludeDir).toString, "-I", (shimDirOf pkg).toString]
    #["-fPIC", "-O2"] "cc"

-- Bundle the shim, the glue, and the C ABI wrapper into one static lib, linked into
-- every exe in the package and whole-archived into libhidama.so.
extern_lib libfdbadapter pkg := do
  let shim ← fdb_shim.o.fetch
  let glue ← fdb_glue.o.fetch
  let wrap ← hidama.o.fetch
  buildStaticLib (pkg.buildDir / "lib" / nameToStaticLib "fdbadapter") #[shim, glue, wrap]

@[default_target]
lean_lib FdbStorage where
  roots := #[`FdbStorage, `CAbi, `SplitRecord]

/-
  libhidama.so — the embeddable C ABI (`hidama.h`). We whole-archive the Lean
  module exports (FdbStorage + CAbi, so the `hd_lean_*` entry points survive) together
  with libfdbadapter (the shim + glue + `hidama.c` wrapper, so the public `hd_*`
  symbols survive), link libfdb_c by absolute path, and take the Lean runtime from
  `libleanshared` (rpath'd to the toolchain). The two archives are fetched through the
  lib/extern-lib facets, so a fresh `lake build libhidama` is never stale.
  Depends on: the Lean runtime it loads is `libleanshared.so` under the rpath below.
-/
@[default_target]
target libhidama pkg : FilePath := do
  let some lib := pkg.findLeanLib? `FdbStorage
    | error "lean_lib FdbStorage not found"
  let some ext := pkg.findExternLib? `libfdbadapter
    | error "extern_lib libfdbadapter not found"
  let exportJob ← lib.staticExport.fetch
  let adapterJob ← ext.static.fetch
  let leanc ← getLeanc
  let leanLibDir := (← getLeanLibDir).toString
  let soFile := pkg.buildDir / "lib" / "libhidama.so"
  -- Lake v4.34.1 removed `buildFileAfterDepArray`; collect the two archive jobs into
  -- one and build the .so after both complete (the `buildStaticLib` idiom).
  let depsJob := Job.collectArray #[exportJob, adapterJob] "libhidama-archives"
  buildFileAfterDep soFile depsJob fun archives => do
    compileSharedLib soFile #[
      "-Wl,--whole-archive", archives[0]!.toString, archives[1]!.toString,
      "-Wl,--no-whole-archive",
      libfdbSo, "-Wl,-rpath," ++ libfdbDir,
      "-L" ++ leanLibDir, "-lleanshared", "-Wl,-rpath," ++ leanLibDir,
      "-lpthread", "-ldl", "-lm"
    ] leanc

@[default_target]
lean_exe fdbsmoke where
  root := `Smoke

@[default_target]
lean_exe fdbstateless where
  root := `Statelessness

@[default_target]
lean_exe fdbmanywriter where
  root := `ManyWriter

@[default_target]
lean_exe fdbrange where
  root := `Range

@[default_target]
lean_exe fdbsplit where
  root := `Split
