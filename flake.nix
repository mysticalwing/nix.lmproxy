{
  description = "LM / Apex secure router client package and NixOS module";

  inputs.nixpkgs.url = "git+https://mirrors.tuna.tsinghua.edu.cn/git/nixpkgs.git?ref=nixos-26.11&shallow=1";

  outputs =
    { self, nixpkgs, ... }:
    let
      system = "x86_64-linux";
      compat = import ./compat.nix;
      mkPackage =
        {
          pkgs,
          vendorApk,
          repoVersion ? builtins.readFile ./VERSION,
        }:
        pkgs.callPackage ./package.nix {
          inherit vendorApk repoVersion;
        };
      mkPackageFromSource =
        {
          pkgs,
          url,
          hash,
          repoVersion ? builtins.readFile ./VERSION,
        }:
        mkPackage {
          inherit pkgs repoVersion;
          vendorApk = pkgs.fetchurl {
            inherit url;
            sha256 = hash;
          };
        };
    in
    {
      lib = {
        inherit compat mkPackage mkPackageFromSource;
      };

      nixosModules.lmproxy = ./module.nix;
      nixosModules.default = ./module.nix;

      packages.${system} = {
        lmproxy-vendor-lock = nixpkgs.legacyPackages.${system}.writeShellApplication {
          name = "lmproxy-vendor-lock";
          runtimeInputs = [
            (nixpkgs.legacyPackages.${system}.python3)
          ];
          text = ''
            exec python3 ${./scripts/update-vendor-lock.py} --package ${compat.package} \
              --min-version ${compat.minVersion} "$@"
          '';
        };
      };
    };
}
