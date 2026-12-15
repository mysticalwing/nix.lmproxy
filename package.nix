# LM / Apex secure router client packaged from a vendor OpenWrt 25.12 APK.
#
# The repository does not pin one APK version. Callers pass a concrete vendor
# APK (path or derivation); this derivation verifies its metadata against
# compat.nix (package name and compatible version range) and installs the
# static Go binary, pinned public geodata, brand metadata, OpenWrt init script
# and the headless CLI.
{
  lib,
  stdenv,
  apk-tools,
  curl,
  jq,
  coreutils,
  writeShellScriptBin,
  compat ? import ./compat.nix,
  repoVersion ? builtins.readFile ./VERSION,
  vendorApk ? null,
}:

let
  pkg = compat.package;
  svc = compat.service;
  srcPath =
    if vendorApk == null then
      throw "lmproxy: vendorApk is required (a vendor OpenWrt APK path or derivation)"

    else
      vendorApk;

  minVersion = lib.escapeShellArg compat.minVersion;

  ctl = writeShellScriptBin "lmproxy-ctl" ''
    export PATH=${
      lib.makeBinPath [
        curl
        jq
        coreutils
      ]
    }
    ${builtins.readFile ./lmproxy-ctl.sh}
  '';
in
stdenv.mkDerivation {
  pname = "lmproxy";
  version = lib.strings.trim repoVersion;

  src = srcPath;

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

    dump=$(${apk-tools}/bin/apk adbdump "$src" 2>/dev/null) || {
      echo "error: cannot read vendor APK metadata: $src" >&2
      exit 1
    }
    meta=$(printf '%s\n' "$dump" | awk '
      /^info:/ { in_info=1; next }
      in_info && /^[^ ]/ { in_info=0; next }
      in_info && /^  name: / { sub(/^  name: /, ""); print "name=" $0 }
      in_info && /^  version: / { sub(/^  version: /, ""); print "version=" $0 }
    ')
    apk_package=$(printf '%s\n' "$meta" | sed -n 's/^name=//p')
    apk_version=$(printf '%s\n' "$meta" | sed -n 's/^version=//p')
    [ -n "$apk_package" ] && [ -n "$apk_version" ] || {
      echo "error: cannot parse package/version from vendor APK metadata" >&2
      exit 1
    }
    if [ "$apk_package" != "${pkg}" ]; then
      echo "error: vendor APK package $apk_package does not match compatible package ${pkg}" >&2
      exit 1
    fi

    apk_base_version="''${apk_version%%-*}"
    version_lt() {
      [ "$1" != "$2" ] && \
        [ "$(printf '%s\n%s\n' "$1" "$2" | ${coreutils}/bin/sort -V | ${coreutils}/bin/head -n1)" = "$1" ]
    }
    if version_lt "$apk_base_version" ${minVersion}; then
      echo "error: vendor APK version $apk_version is older than minimum compatible version ${compat.minVersion}" >&2
      exit 1
    fi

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

  passthru = {
    compat = compat;
  };

  meta = {
    description = "LM / Apex secure router client (vendor OpenWrt package, headless control)";
    license = lib.licenses.gpl3Plus;
    platforms = [ compat.system ];
    mainProgram = "lmproxy-ctl";
  };
}
