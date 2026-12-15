# Parse vendor/lmproxy-manifest.env without relying on Nix's impure eval.
# The manifest is written by scripts/stage-vendor.sh from the APK metadata
# (`apk adbdump`), so package.nix / flake.nix stay in sync with the staged APK.
{ manifest ? ./vendor/lmproxy-manifest.env }:

let
  text = builtins.readFile manifest;

  parseLine =
    line:
    let
      m = builtins.match ''([A-Za-z_][A-Za-z0-9_]*)="(.*)"'' line;
    in
    if m == null then
      null
    else
      {
        name = builtins.elemAt m 0;
        value = builtins.elemAt m 1;
      };

  env = builtins.listToAttrs (
    builtins.filter (x: x != null) (
      map parseLine (builtins.filter builtins.isString (builtins.split "\n" text))
    )
  );

  required =
    key:
    if env ? ${key} && env.${key} != "" then
      env.${key}
    else
      throw "vendor manifest is missing required variable ${key}";

  apkName = required "VENDOR_APK_NAME";
in
{
  inherit apkName;
  apkPath = ./vendor + "/${apkName}";
  package = required "VENDOR_PACKAGE";
  version = required "VENDOR_VERSION";
}
