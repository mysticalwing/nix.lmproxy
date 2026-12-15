{
  description = "LM / Apex secure router client package and NixOS module";

  inputs.nixpkgs.url = "git+https://mirrors.tuna.tsinghua.edu.cn/git/nixpkgs.git?ref=nixos-26.11&shallow=1";

  outputs =
    { self, nixpkgs, ... }:
    let
      system = "x86_64-linux";
      vendorApk = builtins.path {
        path = ./vendor/lmygfbapp-openwrt-speed-25.12-7.5.1-1796493872.apk;
        name = "lmproxy-vendor.apk";
      };
      packageFor =
        pkgs:
        pkgs.callPackage ./package.nix {
          src = vendorApk;
        };
      lmproxyFor = packageFor nixpkgs.legacyPackages.${system};
    in
    {
      packages.${system} = {
        lmproxy = lmproxyFor;
        default = lmproxyFor;
      };

      overlays.default = final: _prev: {
        lmproxy = packageFor final;
      };

      nixosModules.lmproxy =
        { config, lib, pkgs, ... }:
        {
          imports = [ ./module.nix ];
          config = lib.mkIf (config.services.lmproxy.package == null) {
            services.lmproxy.vendorPackage = lib.mkDefault vendorApk;
          };
        };

      nixosModules.default = self.nixosModules.lmproxy;
    };
}
