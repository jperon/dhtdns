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
            static = pkgs.callPackage ./static.nix { };
            static-aarch64 = pkgs.callPackage ./static.nix {
              targetPkgs = pkgs.pkgsCross.aarch64-multiplatform;
            };
            static-armv7 = pkgs.callPackage ./static.nix {
              targetPkgs = pkgs.pkgsCross.armv7l-hf-multiplatform;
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
          packages = [ pkgs.luajitPackages.moonscript pkgs.luajitPackages.dkjson pkgs.luajitPackages.luafilesystem pkgs.luajitPackages.busted ];
        };
      });
    };
}
