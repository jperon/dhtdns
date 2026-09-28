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
        # dhtdns is unified on Lua 5.4 + dhtmod: the default package is the
        # static musl binary for the host architecture.
        default = pkgs.callPackage ./static.nix
          (staticArgsFor pkgs.stdenv.hostPlatform.system);
        dhtmod-lua = pkgs.callPackage ./dhtmod-lua.nix { };
      } // pkgs.lib.optionalAttrs (pkgs.stdenv.hostPlatform.system == "x86_64-linux")
        (let
          cosmocc = pkgs.callPackage ./cosmocc.nix { };
        in {
          inherit cosmocc;
          # Every static flavour links Lua 5.4 + dhtmod and is cross-built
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
          # Trial outputs compiling against the vendored Lua 5.5.0 (the
          # default stays Lua 5.4 until the switch is decided).
          static-lua55 = pkgs.callPackage ./static.nix {
            zigTarget = "x86_64-linux-musl";
            luaVersion = "5.5";
          };
          static-armv7-lua55 = pkgs.callPackage ./static.nix {
            zigTarget = "arm-linux-musleabihf";
            zigCpu = "cortex_a15";
            luaVersion = "5.5";
          };
          cosmo = pkgs.callPackage ./cosmo.nix { cosmoccToolchain = cosmocc; };
          cosmo-lua55 = pkgs.callPackage ./cosmo.nix {
            cosmoccToolchain = cosmocc;
            luaVersion = "5.5";
          };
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
      };
      nixosModules.default = import ./module.nix;
      devShells = forEachSystem (pkgs:
        let
          lua = pkgs.lua5_4.withPackages (p: [ p.busted p.moonscript p.luafilesystem ]);
          dhtmodLua = pkgs.callPackage ./dhtmod-lua.nix { };
        in {
          default = pkgs.mkShell {
            packages = [ lua dhtmodLua ];
            # The suite runs on Lua 5.4 + dhtmod: dhtmod.so must be on
            # LUA_CPATH, and `bit` (absent from stock Lua 5.4) must resolve to
            # cosmo/bit.lua, the same shim the Cosmo/static builds embed as
            # module "bit".
            shellHook = ''
              export LUA_PATH="$PWD/cosmo/?.lua;${lua}/share/lua/5.4/?.lua;${lua}/share/lua/5.4/?/init.lua;;"
              export LUA_CPATH="${dhtmodLua}/lib/lua/5.4/?.so;${lua}/lib/lua/5.4/?.so;;"
            '';
          };
        });
    };
}
