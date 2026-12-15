{ pkgs ? import <nixpkgs> { } }:
pkgs.callPackage ./package.nix {
  src = ./vendor/lmygfbapp-openwrt-speed-25.12-7.5.1-1796493872.apk;
}
