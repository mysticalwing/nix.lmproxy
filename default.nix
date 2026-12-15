{
  pkgs ? import <nixpkgs> { },
  vendorApk,
}:
pkgs.callPackage ./package.nix { inherit vendorApk; }
