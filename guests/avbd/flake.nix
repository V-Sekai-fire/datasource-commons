{
  description = "devshell to build cube.elf, the AVBD netphys guest";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  };

  outputs = { self, nixpkgs, ... }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      # The unwrapped clang + lld from LLVM 21, not the nix stdenv wrapper, which chokes on the RISC-V
      # target; repository-riscv64-sysroot supplies the headers and libraries. elan fetches the Lean
      # releases lean/ (4.34.1) and slang/ (4.29.1) name; slangc turns the Lean-emitted kernels into C++.
      llvm = pkgs.llvmPackages_21;
    in
    {
      devShells.${system}.default = pkgs.stdenvNoCC.mkDerivation {
        name = "avbd-guest-devshell";
        nativeBuildInputs = [
          llvm.clang-unwrapped
          llvm.lld
          llvm.bintools-unwrapped
          pkgs.cmake
          pkgs.ninja
          pkgs.gnupatch
          pkgs.git
          pkgs.curl
          pkgs.elan
          pkgs.shader-slang
        ];
        shellHook = ''
          export PATH=${llvm.clang-unwrapped}/bin:${llvm.lld}/bin:${llvm.bintools-unwrapped}/bin:$PATH
          echo "clang $(clang --version | head -1) $(ld.lld --version | head -1)"
          echo "slangc $(slangc -version 2>&1 | head -1)"
          echo "use: nix develop .  ->  sh tools/build-guest.sh <riscv64-sysroot> <interactor-lean-guest> <netphys-headers>"
        '';
      };
    };
}
