{
  description = "Peer-to-peer DNS service for Yggdrasil";

  inputs.nixpkgs.url = "github:nixos/nixpkgs/nixos-26.05";

  outputs = { self, nixpkgs }:
    let
      systems = [ "x86_64-linux" "aarch64-linux" "armv7l-linux" ];
      forEachSystem = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in {
      packages = forEachSystem (pkgs:
        {
          default = pkgs.callPackage ./default.nix { };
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
      } // prev.lib.optionalAttrs
        (prev.stdenv.hostPlatform.system == "x86_64-linux") {
        dhtdns-static = self.packages.${prev.stdenv.hostPlatform.system}.static;
        dhtdns-cosmo = self.packages.${prev.stdenv.hostPlatform.system}.cosmo;
        dhtdns-cosmo-aarch64 = self.packages.${prev.stdenv.hostPlatform.system}.cosmo-aarch64;
        dhtdns-cosmo-fat = self.packages.${prev.stdenv.hostPlatform.system}.cosmo-fat;
      };
      nixosModules.default = import ./module.nix;
      devShells = forEachSystem (pkgs: {
        default = pkgs.mkShell {
          packages = [ pkgs.luajitPackages.moonscript pkgs.luajitPackages.luafilesystem pkgs.luajitPackages.busted ];
        };
      });
    };
}
