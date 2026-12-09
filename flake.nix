{
  description = "A very basic flake";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
  };

  outputs = inputs: {
    packages = builtins.mapAttrs (system: pkgs: {
      npmpd = pkgs.callPackage ./package.nix {};

      default = inputs.self.packages.${system}.npmpd;
    }) inputs.nixpkgs.legacyPackages;
  };
}
