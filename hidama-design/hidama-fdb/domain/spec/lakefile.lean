import Lake
open Lake DSL

package «hidama-spec»

-- Witness-DAG driver (iterative-deepening + plausible certification), vendored and
-- toolchain-bumped to this package's Lean; see vendor/plausible-witness-dag/VENDOR.md.
require «plausible-witness-dag» from "vendor/plausible-witness-dag"

@[default_target]
lean_lib Hidama

@[default_target]
lean_exe «etnf-golden» where
  root := `Hidama.GoldenReplay

-- Checks the relational store's format against known FDB tuple-layer vectors and its rejected bytes.
lean_exe «store-vectors» where
  root := `Hidama.StoreVectors

-- Writes the codec, rows and programs corpora the C++ codec and catalog read; CI fails if a committed file differs.
lean_exe «store-corpus» where
  root := `Hidama.StoreCorpus

-- Writes the golden exchanges of the logic API over HTTP/3 (docs/design/ecto-wire-v1.md); CI fails if the committed file differs.
lean_exe «wire-corpus» where
  root := `Hidama.WireCorpus

-- Runs the FlowRV frontier witnesses through plausible's deepening ladder.
lean_exe «flowrv-witnesses» where
  root := `Hidama.FlowRVWitnesses

-- Runs the FlowRV multi-hart (SMP) witnesses through plausible's deepening ladder.
lean_exe «flowrv-smp-witnesses» where
  root := `Hidama.FlowRVSmpWitnesses

-- Runs the FlowRV weak-memory (RVWMO) litmus witnesses through plausible's deepening ladder.
lean_exe «flowrv-rvwmo-witnesses» where
  root := `Hidama.FlowRVRvwmoWitnesses

-- Runs the RelEngine frontier witnesses through plausible's deepening ladder.
lean_exe «relengine-witnesses» where
  root := `Hidama.RelEngineWitnesses

-- Runs the system witnesses of the model slice (guarded commit, lease gold, at-most-one-writer)
-- through the Hidama-side Plausible driver.
lean_exe «system-witnesses» where
  root := `Hidama.System.WitnessesMain

-- Runs the fenced-takeover witnesses (replicas take a live lease over after their misses); a CI step of
-- its own, for the time budget.
lean_exe «takeover-witnesses» where
  root := `Hidama.System.TakeoverMain

-- Writes the programs corpus's large blob as desync's chunk store and caibx; CI runs desync on it.
lean_exe «store-desync-export» where
  root := `Hidama.StoreDesyncExport
