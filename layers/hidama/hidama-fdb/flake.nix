{
  description = "hidama — a relational-logic store on FoundationDB";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs = { self, nixpkgs, flake-utils }:
    flake-utils.lib.eachDefaultSystem (system:
      let
        pkgs = import nixpkgs { inherit system; };
        # UTF-8 locale so Elixir/OTP runs utf8, not latin1.
        localeEnv = {
          LANG = "C.UTF-8";
          LC_ALL = "C.UTF-8";
          ELIXIR_ERL_OPTIONS = "+fnu";
        };
        # Toolchains pinned here; CI/CD run the flake rather than ad-hoc installs.
        common = [
          pkgs.elan            # Lean toolchain manager (lean-toolchain pins the version)
          pkgs.clang
          pkgs.pkg-config
          pkgs.foundationdb    # client + server for the integration gates
          pkgs.beam.packages.erlang.elixir
          pkgs.glibcLocales
          pkgs.desync          # the casync chunk store the programs corpus must match (BSD-3-Clause)
          pkgs.zstd            # compresses the exported chunks as desync's store holds them
        ];
        # llvm-mingw (ucrt) for the Windows cross-build is added per-system where available.
      in {
        devShells.default = pkgs.mkShell ({
          packages = common;
        } // localeEnv);

        # `nix flake check` runs the spec build + integration gates (filled in per milestone).
        checks = {
          # The browser client's offline tests, under the flake's pinned nodejs. Every file runs so a
          # red run names all of its failures, not just the first.
          cube-sandbox-client = pkgs.runCommand "cube-sandbox-client-tests"
            { nativeBuildInputs = [ pkgs.nodejs ]; } ''
            cd ${./spike/5020-cube-sandbox}
            export PAGES_WORKFLOW_FILE=${./.github/workflows/cube-sandbox-pages.yml}
            # The scene library build the page loads, for the headless VR check of the capsule shadows.
            export SCENE_LIBRARY_SCRIPT=${pkgs.fetchurl {
              url = "https://cdn.jsdelivr.net/npm/babylonjs@7.54.3/babylon.js";
              sha256 = "0fjjxbvxnwcgs9w0cssmmagl25bgfg3hgqiwf28jbhii9ky8h022";
            }}
            status=0
            for suite in selftest loopback hazards webmcp-gate space-view hold-gate send-queue-gate discovery-gate divergence-gate pointer-velocity-gate rotation-gate datagram-gate bad-internet-gate heartbeat-gate correction-gate probe-gate tick-gate prop-payload-gate capsule-shadow-gate holder-mark-gate; do
              echo "== net/$suite.mjs"
              node net/$suite.mjs || status=1
            done
            [ "$status" -eq 0 ] || exit 1
            touch $out
          '';
        };
      });
}
