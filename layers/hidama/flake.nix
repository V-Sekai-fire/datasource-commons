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

      # The resident rv64gc MuJoCo guest ELF that resident_proof drives. The riscv64 sysroot and MuJoCo 3.14.0
      # archives (ThinLTO bitcode from clang 23.1.1) come from interactor-mujoco-sandbox-demo-guest at a pinned
      # revision; nixpkgs' clang 23 links them in place of that repo's pixi env. Unwrapped clang: the nix
      # wrapper would add host flags.
      mujocoGuestDemo = pkgs.fetchFromGitHub {
        owner = "V-Sekai-fire";
        repo = "interactor-mujoco-sandbox-demo-guest";
        rev = "6fec7717bc103fee373a48b0269123d1dedd1c96";
        hash = "sha256-j3So21Y7oyEIcyoAbf/ukJ5h6SvyisEO4UlBD6ykO9I=";
      };
      mujocoGuestToolchain = pkgs.symlinkJoin {
        name = "mujoco-guest-toolchain";
        paths = [ pkgs.llvmPackages_23.clang-unwrapped pkgs.llvmPackages_23.lld pkgs.llvmPackages_23.llvm ];
      };
      mujocoGuest = pkgs.stdenvNoCC.mkDerivation {
        pname = "mjc-world-guest";
        version = "0-unstable";
        src = pkgs.lib.fileset.toSource {
          root = ./.;
          fileset = pkgs.lib.fileset.unions [
            ./guests/mjc_world_guest.c
            ./guests/mjc_world_guest.build.sh
            ./include/netphys/netphys_motion_sample.h
            ./include/netphys/netphys_hand_track.h
            ./include/netphys/netphys_rotation_codes.h
          ];
        };
        dontConfigure = true;
        buildPhase = ''
          runHook preBuild
          DEMO=${mujocoGuestDemo} GUEST_TOOLCHAIN_BIN=${mujocoGuestToolchain}/bin \
            bash guests/mjc_world_guest.build.sh mjc_world_guest.elf
          runHook postBuild
        '';
        installPhase = ''
          runHook preInstall
          install -Dm644 mjc_world_guest.elf "$out/share/mjc_world_guest.elf"
          runHook postInstall
        '';
        dontFixup = true;
      };

      # clang-format pinned at 19, the major this tree is formatted with, under the name the prek hook calls.
      clangFormat19 = pkgs.writeShellScriptBin "clang-format-19" ''
        exec ${pkgs.llvmPackages_19.clang-tools}/bin/clang-format "$@"
      '';
    in
    {
      packages.${system} = {
        inherit libfdb_c;
        netphysd = mkNetphysBinaries { pname = "hidama-netphysd"; targets = [ "netphysd" ]; };
        seed = mkNetphysBinaries { pname = "hidama-seed"; targets = [ "seed" ]; };
        netphys-wtclient = mkNetphysBinaries { pname = "hidama-netphys-wtclient"; targets = [ "netphys_wtclient" ]; };
        netphys-loadclient = mkNetphysBinaries { pname = "hidama-netphys-loadclient"; targets = [ "netphys_loadclient" ]; };
        netphys-tools = mkNetphysBinaries { pname = "hidama-netphys-tools"; targets = netphysToolTargets; };
        mujoco-guest = mujocoGuest;
        default = self.packages.${system}.netphysd;
      };

      # The tools of the CI jobs, so a job and the desk run the same versions.
      devShells.${system} = {
        # The prek hooks of .pre-commit-config.yaml: nix develop .#format --command prek run --all-files
        format = pkgs.mkShell { packages = [ pkgs.prek pkgs.git clangFormat19 ]; };
        reuse = pkgs.mkShell { packages = [ pkgs.reuse ]; };
        # The Ecto adapters (hidama-fdb/adapters): OTP 27 and Elixir 1.18, cmake, and the system libraries the
        # rocksdb and quic NIFs find (a runner image has them; without zstd, rocksdb falls back to a bundled copy
        # its package does not ship).
        ecto = pkgs.mkShell {
          packages = [
            pkgs.beam.packages.erlang_27.elixir_1_18
            pkgs.beam.packages.erlang_27.erlang
            pkgs.cmake
            pkgs.pkg-config
            pkgs.git
          ];
          buildInputs = [ pkgs.openssl pkgs.zlib pkgs.bzip2 pkgs.lz4 pkgs.snappy pkgs.zstd ];
          LANG = "C.UTF-8";
        };
        # The local lab's checks (hidama-fdb/lab): shellcheck, node, and systemd-analyze for the user units.
        lab = pkgs.mkShell { packages = [ pkgs.shellcheck pkgs.nodejs pkgs.systemd pkgs.git ]; };
      };
    };
}
