# LM / Apex secure router client packaged from the vendor OpenWrt 25.12 APK.
#
# The vendor archive is an APK v3 container (ADBd deflate-wrapped ADB package).
# apk-tools extracts the package data without running any vendor scripts; the
# resulting derivation installs the static Go binary, its pinned public
# geodata, brand metadata, the OpenWrt init script and the headless CLI.
{
  lib,
  stdenv,
  apk-tools,
  curl,
  jq,
  coreutils,
  writeShellScriptBin,
  src ? ./vendor/lmygfbapp-openwrt-speed-25.12-7.5.1-1796493872.apk,
}:

let
  svc = "apex_ua_net_lmcl_82bf42b23026";
  pkg = "apex-ua-net-lmcl-82bf42b23026";

  ctl = writeShellScriptBin "lmproxy-ctl" ''
    export PATH=${lib.makeBinPath [
      curl
      jq
      coreutils
    ]}
    ${builtins.readFile ./lmproxy-ctl.sh}
  '';
in
stdenv.mkDerivation {
  pname = "lmproxy";
  version = "7.5.1-r1796494606";

  inherit src;

  nativeBuildInputs = [ apk-tools ];

  # Keep the prebuilt Go binary and the OpenWrt init script byte-for-byte
  # intact. In particular the init script's shebang is `#!/bin/sh /etc/rc.common`.
  dontPatchShebangs = true;
  dontPatchELF = true;
  dontStrip = true;
  dontConfigure = true;
  dontBuild = true;

  unpackPhase = ''
    runHook preUnpack
    mkdir -p extract
    ${apk-tools}/bin/apk --allow-untrusted extract --destination extract "$src"
    runHook postUnpack
  '';

  installPhase = ''
    runHook preInstall

    mkdir -p "$out/bin" "$out/libexec/lmproxy" "$out/etc/init.d"
    mkdir -p "$out/share/${pkg}" "$out/share/doc/${pkg}"

    install -m 0755 "extract/usr/bin/${svc}" "$out/libexec/lmproxy/${svc}"
    install -m 0755 "extract/etc/init.d/${svc}" "$out/etc/init.d/${svc}"

    install -m 0644 "extract/usr/share/${pkg}/brand.json" "$out/share/${pkg}/brand.json"
    cp -r "extract/usr/share/${pkg}/geodata" "$out/share/${pkg}/geodata"
    find "$out/share/${pkg}/geodata" -type f -exec chmod 0644 {} +

    install -m 0644 "extract/usr/share/doc/${pkg}/LICENSE" "$out/share/doc/${pkg}/LICENSE"
    install -m 0644 "extract/usr/share/doc/${pkg}/README.md" "$out/share/doc/${pkg}/README.md"
    install -m 0644 "extract/usr/share/doc/${pkg}/SECURE-OPENWRT.md" "$out/share/doc/${pkg}/SECURE-OPENWRT.md"

    install -m 0755 "${ctl}/bin/lmproxy-ctl" "$out/bin/lmproxy-ctl"

    runHook postInstall
  '';

  meta = {
    description = "LM / Apex secure router client (vendor OpenWrt package, headless control)";
    license = lib.licenses.gpl3Plus;
    platforms = [ "x86_64-linux" ];
    mainProgram = "lmproxy-ctl";
  };
}
