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
        } // pkgs.lib.optionalAttrs (pkgs.stdenv.hostPlatform.system == "x86_64-linux") {
          static = pkgs.callPackage ./static.nix { };
          cosmo = pkgs.callPackage ./cosmo.nix { };
          cosmo-aarch64 = pkgs.callPackage ./cosmo.nix { arch = "aarch64"; };
        });
      nixosModules.default = import ./module.nix;
      devShells = forEachSystem (pkgs: {
        default = pkgs.mkShell {
          packages = [ pkgs.luajitPackages.moonscript pkgs.luajitPackages.dkjson pkgs.luajitPackages.luafilesystem pkgs.luajitPackages.busted ];
        };
      });
    };
}
