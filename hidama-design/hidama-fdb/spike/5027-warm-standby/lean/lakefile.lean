import Lake
open Lake DSL System

/-
  Spike 5027 (Lean) — a throwaway Lake package that reuses the repo's FDB C-ABI adapter in place
  (Hidama/Adapter/Fdb) to drive a real scratch FoundationDB. It compiles only the shim + glue it
  needs (l_fs_* for FdbStorage) and links libfdb_c, mirroring the adapter's own lakefile flags.
-/

elab "envOr " name:str " else " dflt:str : term => do
  let v := (← IO.getEnv name.getString).getD dflt.getString
  return Lean.mkStrLit v

def libfdbSo : String := envOr "HIDAMA_LIBFDB_C" else "/home/fire/fdb-fork/hdr/usr/lib/libfdb_c.so"
def libfdbDir : String := ((FilePath.mk libfdbSo).parent.getD (FilePath.mk "/")).toString
def fdbIncludeDir : String := envOr "HIDAMA_INCLUDE" else "/home/fire/fdb-fork/hdr/usr/include"

-- Reach the adapter package and the shared C shim from this package dir (…/spike/5027-warm-standby/lean).
def adapterDir (pkg : NPackage n) : FilePath := pkg.dir / ".." / ".." / ".." / "Hidama" / "Adapter" / "Fdb"
def shimDir (pkg : NPackage n) : FilePath := pkg.dir / ".." / ".." / ".." / "c"

package «spike5027lean» where
  moreLinkArgs := #[ libfdbSo, "-Wl,-rpath," ++ libfdbDir, "-lpthread", "-ldl", "-lm" ]

target fdb_shim.o pkg : FilePath := do
  let o := pkg.buildDir / "ffi" / "fdb_shim.o"
  let src ← inputTextFile <| shimDir pkg / "fdb_shim.c"
  buildO o src #["-I", fdbIncludeDir, "-I", (shimDir pkg).toString] #["-fPIC", "-O2"] "cc"

target fdb_glue.o pkg : FilePath := do
  let o := pkg.buildDir / "ffi" / "fdb_glue.o"
  let src ← inputTextFile <| adapterDir pkg / "ffi" / "glue.c"
  buildO o src
    #["-I", (← getLeanIncludeDir).toString, "-I", fdbIncludeDir, "-I", (shimDir pkg).toString]
    #["-fPIC", "-O2"] "cc"

extern_lib libspike5027ffi pkg := do
  let shim ← fdb_shim.o.fetch
  let glue ← fdb_glue.o.fetch
  buildStaticLib (pkg.buildDir / "lib" / nameToStaticLib "spike5027ffi") #[shim, glue]

lean_lib FdbStorage where
  srcDir := "../../../Hidama/Adapter/Fdb"
  roots := #[`FdbStorage]

@[default_target]
lean_exe warmstandby where
  root := `WarmStandby
