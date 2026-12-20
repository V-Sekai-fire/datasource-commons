# Windows service packaging (nssm)

Run the cross-built FoundationDB binaries as Windows services on the desk. The binaries come from
the Nix flake's Windows cross outputs, built on a Linux host ("NixOS-only, even for Windows"). This
folder only registers them with Windows' service manager through [nssm](https://nssm.cc/) (the
Non-Sucking Service Manager).

## 1. Build the binaries (on a Linux/NixOS host)

```sh
nix build .#libfdb_c-windows    # -> result/lib/fdb_c.dll
nix build .#fdbserver-windows   # -> result/bin/fdbserver.exe
nix build .#netphysd-windows    # -> result/bin/netphysd.exe   (see "netphysd status" below)
```

Each `result` is a PE32+ artifact. Copy `fdbserver.exe`, `fdb_c.dll` (and `netphysd.exe` when
available) into one folder on the Windows desk, e.g. `C:\fdb`.

### Build status (2026-12-03)

The llvm-mingw toolchain and every C/C++ dependency cross-build cleanly to Windows COFF
(`.#{llvm-mingw,zlib-windows,lz4-windows,boost-windows,openssl-windows}`), and FDB's cmake configure
fully passes. The three FDB outputs above do not yet produce binaries. FDB's `flow` layer requires
MSVC on Windows: `flow/include/flow/Platform.h:74` does `#error "Visual Studio 2010 required on this
platform"`, and `FastAlloc.h`/`swift.h` assume `_aligned_malloc` / POSIX pthreads. The PE32+ binaries
need an llvm-mingw path in flow's platform layer. This packaging and the flake outputs are ready for
that. The install script below works as soon as the binaries exist.

## 2. Get nssm (a Windows .exe, not built by Nix)

Download `nssm-2.24.zip` from <https://nssm.cc/release/nssm-2.24.zip>, or build it from
<https://git.nssm.cc/>. Put the win64 `nssm.exe` on `PATH`, or pass its full path to the installer
through the `NSSM` environment variable.

## 3. Install the services

From an elevated Command Prompt:

```bat
set FDB_HOME=C:\fdb
install-services.cmd %FDB_HOME%
net start fdbserver
```

`install-services.cmd` registers `fdbserver` (auto-start) with data and log dirs under `FDB_HOME`,
and with rotated stdout/stderr logs. If `netphysd.exe` is present, it also registers `netphysd` with
a `DependOnService fdbserver` ordering. `uninstall-services.cmd` removes both.

These variables tune the installer. Edit them at the top of `install-services.cmd`, or export them
before you run it: `FDB_PORT` (default `127.0.0.1:4700`), `NETPHYS_PORT` (default `4710`),
`NETPHYS_CONFIG_DIR`, `DATADIR`, `LOGDIR`.

## Config is external and reloadable (no baked-in secrets)

The nix-built binary and the service definition contain no cert, key, FDB cluster file, or token. The
installer points the services at a runtime config directory outside the artifact, by default
`%PROGRAMDATA%\netphys` (override with `NETPHYS_CONFIG_DIR`). That directory holds:

- `fdb.cluster`, the FDB cluster descriptor (passed as `-C` and to netphysd as `--cluster-file`),
- the WebTransport cert + key netphysd terminates with,
- `fdbserver.conf` / knob overrides.

The installer hands that directory to both services as the `NETPHYS_CONFIG_DIR` environment variable
(nssm `AppEnvironmentExtra`), and on the command line. This mirrors how netphysd loads certs on
Linux: a reloadable path plus a discovery hash, not a compiled-in path.

To rotate a cert or change config, drop a file into `%PROGRAMDATA%\netphys` and restart the service
(`nssm restart netphysd`). This never needs a rebuild or reinstall. If and when the binary gains a
reload-on-signal path, the restart becomes a reload. Keep `FDB_HOME` (the binaries) and
`NETPHYS_CONFIG_DIR` (the secrets and config) as separate directories, so a binary redeploy never
touches the certs and a cert rotation never touches the binary.

## netphysd status

`nix build .#netphysd-windows` does not yet produce `netphysd.exe`. Its prod seam-B driver
(`fdbserver/netphys/netphysd_main.cpp`) is POSIX-only: it uses `epoll`, `eventfd`, `getrandom`, and
`sys/socket.h`, none of which exist under mingw/Windows. A Windows binary needs that driver ported to
Winsock + IOCP. The templated netphys core, `libfdb_c`, and `fz` are platform-neutral and do cross.
The flake output and this installer are wired for it. Only the driver port is missing.
