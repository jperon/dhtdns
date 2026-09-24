{
  description = "Peer-to-peer DNS service for Yggdrasil";

  inputs.nixpkgs.url = "github:nixos/nixpkgs/nixos-26.05";

  outputs = { self, nixpkgs }:
    let
      systems = [ "x86_64-linux" "aarch64-linux" "armv7l-linux" ];
      forEachSystem = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in {
      packages = forEachSystem (pkgs: {
        default = pkgs.callPackage ./default.nix { };
      });
      nixosModules.default = import ./module.nix;
      devShells = forEachSystem (pkgs: {
        default = pkgs.mkShell {
          packages = [ pkgs.luajitPackages.moonscript pkgs.luajitPackages.dkjson pkgs.luafilesystem pkgs.luajitPackages.busted ];
        };
      });
    };
}
