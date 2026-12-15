{
  description = "hidama-netphysd: the netphysd server and its tools, over the vendored hidama layers";

  # The FoundationDB fork is the one input: it pins nixpkgs and builds the libfdb_c netphysd links.
  inputs.foundationdb.url = "github:V-Sekai-fire/datasource-foundationdb/35ef15ed9fb9fc01b5d2ba0140aaf13e0ae9c190";

  outputs =
    { self, foundationdb }:
    let
      system = "x86_64-linux";
      pkgs = foundationdb.inputs.nixpkgs.legacyPackages.${system};
      libfdb_c = foundationdb.packages.${system}.libfdb_c;

      # The binaries read only these, so an edit to CI, docs, workloads or guests rebuilds nothing.
      source = pkgs.lib.fileset.toSource {
        root = ./.;
        fileset = pkgs.lib.fileset.unions [ ./CMakeLists.txt ./include ./src ./tools ./third_party ];
      };

      # Every binary is built by the same CMake project; `targets` picks which. The RUNPATH names the
      # libfdb_c store path, as the fork's netphysd has it.
      mkNetphysBinaries =
        { pname, targets }:
        pkgs.stdenv.mkDerivation {
          inherit pname;
          version = "8.0.1";
          src = source;
          nativeBuildInputs = [ pkgs.cmake pkgs.ninja ];
          cmakeFlags = [ "-DCMAKE_BUILD_TYPE=Release" "-DNETPHYS_LIBFDB_C_PREFIX=${libfdb_c}" ];
          ninjaFlags = targets;
          installPhase = ''
            runHook preInstall
            mkdir -p "$out/bin"
            for target in ${toString targets}; do
              cp "bin/$target" "$out/bin/"
              storeRunpath=$(patchelf --print-rpath "$out/bin/$target" | tr ':' '\n' | { grep "^$NIX_STORE/" || true; } | paste -sd: -)
              if readelf -d "$out/bin/$target" | grep -q 'libfdb_c.so'; then
                patchelf --set-rpath "${libfdb_c}/lib''${storeRunpath:+:$storeRunpath}" "$out/bin/$target"
              else
                patchelf --set-rpath "$storeRunpath" "$out/bin/$target"
              fi
            done
            runHook postInstall
          '';
        };

      netphysToolTargets = [
        "lease_differential"
        "merge_differential"
        "route_differential"
        "ghost_differential"
        "throw_across_proof"
        "ghost_replay_proof"
        "resident_proof"
        "space_feed_proof"
        "predict_differential"
      ];
    in
    {
      packages.${system} = {
        inherit libfdb_c;
        netphysd = mkNetphysBinaries { pname = "hidama-netphysd"; targets = [ "netphysd" ]; };
        seed = mkNetphysBinaries { pname = "hidama-seed"; targets = [ "seed" ]; };
        netphys-wtclient = mkNetphysBinaries { pname = "hidama-netphys-wtclient"; targets = [ "netphys_wtclient" ]; };
        netphys-loadclient = mkNetphysBinaries { pname = "hidama-netphys-loadclient"; targets = [ "netphys_loadclient" ]; };
        netphys-tools = mkNetphysBinaries { pname = "hidama-netphys-tools"; targets = netphysToolTargets; };
        default = self.packages.${system}.netphysd;
      };
    };
}
