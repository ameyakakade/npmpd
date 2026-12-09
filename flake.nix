{
  description = "A very basic flake";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
  };

  outputs = inputs: {
    packages = builtins.mapAttrs (system: pkgs: {
      fdsa = pkgs.callPackage ./package.nix {};

      default = inputs.self.packages.${system}.fdsa;
    }) inputs.nixpkgs.legacyPackages;
  };
}
