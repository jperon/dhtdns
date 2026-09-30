# Pinned WinSW (Windows Service Wrapper) 2.12.0, as a faithful copy of the
# official GitHub release: the self-contained .NET x64 wrapper, renamed from
# `WinSW-x64.exe` to `bin/winsw.exe`. Fixed-output (the exe is hashed) so it
# is cached and stays pure and offline.
#
# `nix build .#winsw` runs on x86_64-linux (the Nix machine that fetches it),
# but the wrapper it produces only runs on Windows x64.
{ lib
, stdenvNoCC
, fetchurl
, version ? "2.12.0"
, srcBinary ? fetchurl {
    url = "https://github.com/winsw/winsw/releases/download/v${version}/WinSW-x64.exe";
    # sha256 05b82d46ad331cc16bdc00de5c6332c1ef818df8ceefcd49c726553209b3a0da
    hash = "sha256-BbgtRq0zHMFr3ADeXGMywe+BjfjO781JxyZVMgmzoNo=";
  }
}:
stdenvNoCC.mkDerivation {
  pname = "winsw";
  inherit version;
  src = srcBinary;

  dontUnpack = true;
  dontConfigure = true;
  dontBuild = true;
  dontFixup = true;

  # WinSW requires its configuration file to sit next to the executable and to
  # be named after it without the extension, so `install-windows.ps1` copies
  # this file to <InstallDir>/dhtdns-service.exe and writes
  # <InstallDir>/dhtdns-service.xml.
  installPhase = ''
    runHook preInstall
    mkdir -p "$out/bin"
    cp "$src" "$out/bin/winsw.exe"
    runHook postInstall
  '';

  meta = {
    description = "Windows Service Wrapper, release ${version} (x64 self-contained bundle)";
    homepage = "https://github.com/winsw/winsw";
    license = lib.licenses.mit;
    platforms = [ "x86_64-linux" ];
  };
}
