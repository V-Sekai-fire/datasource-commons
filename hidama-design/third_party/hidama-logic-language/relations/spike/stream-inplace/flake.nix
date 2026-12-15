{
  description = "Spike: the kernel's stream nodes rewritten in place (an isolated Lean model)";
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  outputs = { self, nixpkgs }:
    let pkgs = nixpkgs.legacyPackages.x86_64-linux; in {
      # lean4 from nixpkgs: the model uses only Lean's core library, no Lake packages.
      devShells.x86_64-linux.default = pkgs.mkShell { packages = [ pkgs.lean4 ]; };
    };
}
