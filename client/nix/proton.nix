# GE-Proton from nixpkgs, patched to run inside a Nix build, and the environment a Windows program needs
# under it there. Its prebuilt binaries expect a normal Linux filesystem layout, so autoPatchelf points the
# 64-bit side at nixpkgs libraries, and the 32-bit side (Proton still starts 32-bit helpers) gets 32-bit
# glibc by hand.
# Use: let p = import ./proton.nix { inherit pkgs; }; in a build script runs p.environment, then
# p.proton/bin/wine program.exe.
{ pkgs }:
let
  lib = pkgs.lib;
  protonLibraries32 = with pkgs.pkgsi686Linux; [
    glibc
    stdenv.cc.cc.lib
    freetype
    fontconfig
    gnutls
    zlib
    xorg.libX11
    xorg.libXext
    libGL
    vulkan-loader
  ];
  proton = pkgs.stdenv.mkDerivation {
    pname = "proton-patched";
    version = pkgs.proton-ge-bin.version;
    src = pkgs.proton-ge-bin.steamcompattool;
    nativeBuildInputs = [
      pkgs.autoPatchelfHook
      pkgs.file
      pkgs.patchelf
    ];
    buildInputs =
      (with pkgs; [
        stdenv.cc.cc.lib
        freetype
        fontconfig
        libGL
        vulkan-loader
        xorg.libX11
        xorg.libXext
        xorg.libXcursor
        xorg.libXi
        xorg.libXrandr
        xorg.libXrender
        xorg.libXfixes
        xorg.libXcomposite
        gnutls
        libunwind
        sdl2-compat
        zlib
        libpulseaudio
        alsa-lib
        dbus
        udev
        wayland
        libxkbcommon
      ])
      ++ protonLibraries32;
    # Codec, network and GPU vendor libraries Proton carries for games; a headless run needs none.
    autoPatchelfIgnoreMissingDeps = true;
    dontConfigure = true;
    dontBuild = true;
    installPhase = "cp -rL files $out";
    postFixup = ''
      for f in $(find $out/lib/wine/i386-unix -type f); do
        if file -b "$f" | grep -q 'ELF 32-bit'; then
          if patchelf --print-interpreter "$f" > /dev/null 2>&1; then
            patchelf --set-interpreter ${pkgs.pkgsi686Linux.glibc}/lib/ld-linux.so.2 "$f"
          fi
          patchelf --set-rpath "$out/lib/wine/i386-unix:$out/lib/i386-linux-gnu:${lib.makeLibraryPath protonLibraries32}" "$f" 2> /dev/null || true
        fi
      done
    '';
  };
  # The environment a Windows program needs under Proton in a build: a prefix, a runtime directory,
  # and the fonts and libraries Wine opens by name.
  environment = ''
    export HOME="$TMPDIR/home" WINEPREFIX="$TMPDIR/wine" WINEDEBUG=-all XDG_RUNTIME_DIR="$TMPDIR/xdg"
    mkdir -p "$HOME" "$XDG_RUNTIME_DIR" && chmod 700 "$XDG_RUNTIME_DIR"
    export FONTCONFIG_FILE=${pkgs.makeFontsConf { fontDirectories = [ pkgs.dejavu_fonts ]; }}
    export LD_LIBRARY_PATH=${
      lib.makeLibraryPath [
        pkgs.freetype
        pkgs.pkgsi686Linux.freetype
        pkgs.fontconfig.lib
        pkgs.pkgsi686Linux.fontconfig.lib
        pkgs.gnutls
        pkgs.pkgsi686Linux.gnutls
      ]
    }
    ${proton}/bin/wine wineboot --init > /dev/null 2>&1 || true
  '';

in
{
  inherit proton environment;
}
