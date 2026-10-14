{
  description = "Peer-to-peer DNS service for Yggdrasil";

  inputs.nixpkgs.url = "github:nixos/nixpkgs/nixos-26.05";

  outputs = { self, nixpkgs }:
    let
      systems = [ "x86_64-linux" "aarch64-linux" "armv7l-linux" ];
      forEachSystem = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});

      # `zig cc -target` triple for the static musl build matching each host
      # architecture. `.#default` is that static binary; the x86_64-linux
      # flavour is also exposed as `.#static` below.
      staticArgsFor = system:
        if system == "x86_64-linux" then { zigTarget = "x86_64-linux-musl"; }
        else if system == "aarch64-linux" then { zigTarget = "aarch64-linux-musl"; }
        else if system == "armv7l-linux" then {
          zigTarget = "arm-linux-musleabihf";
          zigCpu = "cortex_a15";
        }
        else { };
    in {
      packages = forEachSystem (pkgs: {
        # dhtdns is unified on Lua 5.5 + dhtmod: the default package is the
        # static musl binary for the host architecture.
        default = pkgs.callPackage ./static.nix
          (staticArgsFor pkgs.stdenv.hostPlatform.system);
        dhtmod-lua = pkgs.callPackage ./dhtmod-lua.nix { };
      } // pkgs.lib.optionalAttrs (pkgs.stdenv.hostPlatform.system == "x86_64-linux")
        (let
          cosmocc = pkgs.callPackage ./cosmocc.nix { };
        in {
          inherit cosmocc;
          # WinSW 2.12.0 (x64 self-contained) is the standard Windows
          # installation mechanism: `cosmo/install-windows.ps1` copies
          # `bin/winsw.exe` as `dhtdns-service.exe` and registers the service.
          winsw = pkgs.callPackage ./winsw.nix { };
          # Every static flavour links Lua 5.5 + dhtmod and is cross-built
          # with `zig cc` (musl + compiler-rt from the binary cache), so no
          # GCC cross toolchain, `pkgsCross` or `pkgsStatic` is evaluated.
          static = pkgs.callPackage ./static.nix {
            zigTarget = "x86_64-linux-musl";
          };
          static-aarch64 = pkgs.callPackage ./static.nix {
            zigTarget = "aarch64-linux-musl";
          };
          # Tuned for the OpenWrt ipq806x target (Krait: ARMv7-A, NEON,
          # VFPv4): `arm-linux-musleabihf` with `-mcpu=cortex_a15`.
          static-armv7 = pkgs.callPackage ./static.nix {
            zigTarget = "arm-linux-musleabihf";
            zigCpu = "cortex_a15";
          };
          # UPX-compressed for the OpenWrt router flash; never for Android.
          static-armv7-upx = pkgs.callPackage ./static.nix {
            zigTarget = "arm-linux-musleabihf";
            zigCpu = "cortex_a15";
            useUpx = true;
          };
          # Kobo Mini (Freescale i.MX50x, Cortex-A8): same hard-float
          # triplet as OpenWrt but tuned `-mcpu=cortex_a8`, i.e. ARMv7-A +
          # VFPv3 without the integer division instructions of cortex_a15.
          static-armv7-kobo = pkgs.callPackage ./static.nix {
            zigTarget = "arm-linux-musleabihf";
            zigCpu = "cortex_a8";
          };
          cosmo = pkgs.callPackage ./cosmo.nix { cosmoccToolchain = cosmocc; };
          cosmo-aarch64 = pkgs.callPackage ./cosmo.nix {
            cosmoccToolchain = cosmocc;
            arch = "aarch64";
          };
          cosmo-fat = pkgs.callPackage ./cosmo.nix {
            cosmoccToolchain = cosmocc;
            fat = true;
          };
        }));
      # Overlay exposing every flavour as `pkgs.dhtdns*`, so a NixOS config
      # can select one with `services.dhtdns.package` (e.g.
      # `pkgs.dhtdns` for the static musl build, `pkgs.dhtdns-cosmo` for the
      # x86_64 Cosmopolitan APE). The non-x86_64 flavours only exist on
      # x86_64-linux (they are cross-built there).
      overlays.default = final: prev: {
        dhtdns = self.packages.${prev.stdenv.hostPlatform.system}.default;
        dhtmod-lua = self.packages.${prev.stdenv.hostPlatform.system}.dhtmod-lua;
      } // prev.lib.optionalAttrs
        (prev.stdenv.hostPlatform.system == "x86_64-linux") {
        dhtdns-static = self.packages.${prev.stdenv.hostPlatform.system}.static;
        dhtdns-cosmo = self.packages.${prev.stdenv.hostPlatform.system}.cosmo;
        dhtdns-cosmo-aarch64 = self.packages.${prev.stdenv.hostPlatform.system}.cosmo-aarch64;
        dhtdns-cosmo-fat = self.packages.${prev.stdenv.hostPlatform.system}.cosmo-fat;
        winsw = self.packages.${prev.stdenv.hostPlatform.system}.winsw;
      };
      nixosModules.default = import ./module.nix;
      devShells = forEachSystem (pkgs:
        let
          lua = pkgs.lua5_5.withPackages (p: [ p.busted p.moonscript p.luafilesystem ]);
          dhtmodLua = pkgs.callPackage ./dhtmod-lua.nix { };
        in {
          default = pkgs.mkShell {
            packages = [ lua dhtmodLua ];
            # The suite runs on Lua 5.5 + dhtmod: dhtmod.so must be on
            # LUA_CPATH, and `bit` (absent from stock Lua 5.5) must resolve to
            # cosmo/bit.lua, the same shim the Cosmo/static builds embed as
            # module "bit".
            shellHook = ''
              export LUA_PATH="$PWD/cosmo/?.lua;${lua}/share/lua/5.5/?.lua;${lua}/share/lua/5.5/?/init.lua;;"
              export LUA_CPATH="${dhtmodLua}/lib/lua/5.5/?.so;${lua}/lib/lua/5.5/?.so;;"
            '';
          };
        });
    };
}
