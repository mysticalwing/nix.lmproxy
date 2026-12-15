#!/usr/bin/env bash
# Verify/stage the raw vendor OpenWrt 25.12 APK and keep the manifest in sync.
# Metadata (package name and version) is parsed from the APK with `apk adbdump`;
# the archive itself is never executed or unpacked by this script.
set -euo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
MANIFEST="$REPO_ROOT/vendor/lmproxy-manifest.env"
APK=""
APK_SET=0
UPDATE=0
APK_TOOL="${APK_TOOL:-apk}"

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
info() { printf '==> %s\n' "$*"; }

usage() {
  cat <<'USAGE'
Usage: stage-vendor.sh [--apk PATH] [--update]

Without --apk, validates the APK already in vendor/ against the manifest,
including the parsed package name and version.

With --apk PATH, verifies that APK's SHA-256 and parsed metadata match the
manifest, then copies it to vendor/<VENDOR_APK_NAME> if needed.

With --apk PATH --update, stages a new APK version: parses its metadata with
`apk adbdump`, updates vendor/lmproxy-manifest.env (VENDOR_APK_NAME,
VENDOR_APK_SHA256, VENDOR_PACKAGE, VENDOR_VERSION) and removes the previous
vendor APK when the filename changes.

Set APK_TOOL to override the apk binary (default: `apk` from PATH), for example:
  nix shell nixpkgs#apk-tools -c scripts/stage-vendor.sh [--apk PATH] [--update]
USAGE
}

while [ $# -gt 0 ]; do
  case "$1" in
    --apk)
      [ $# -ge 2 ] || die "--apk requires a path"
      APK="$2"
      APK_SET=1
      shift 2
      ;;
    --update) UPDATE=1; shift ;;
    -h | --help) usage; exit 0 ;;
    *) die "unknown option: $1" ;;
  esac
done

[ "$APK_SET" -eq 0 ] && [ "$UPDATE" -eq 1 ] && die "--update requires --apk PATH"

require_apk_tool() {
  command -v "$APK_TOOL" >/dev/null 2>&1 || die \
    "apk-tools not found (${APK_TOOL}); run via: nix shell nixpkgs#apk-tools -c $0 ..."
}

# Sets META_PACKAGE and META_VERSION from the APK info block.
parse_apk_meta() {
  local file="$1" dump meta
  require_apk_tool
  dump=$("$APK_TOOL" adbdump "$file" 2>/dev/null) || die "cannot read APK metadata: $file"
  meta=$(printf '%s\n' "$dump" | awk '
    /^info:/ { in_info=1; next }
    in_info && /^[^ ]/ { in_info=0; next }
    in_info && /^  name: / { sub(/^  name: /, ""); name=$0 }
    in_info && /^  version: / { sub(/^  version: /, ""); version=$0 }
    END {
      if (name == "" || version == "") exit 1
      print name "\n" version
    }
  ') || die "cannot parse package name/version from APK metadata: $file"
  META_PACKAGE=$(printf '%s\n' "$meta" | sed -n '1p')
  META_VERSION=$(printf '%s\n' "$meta" | sed -n '2p')
  [ -n "$META_PACKAGE" ] || die "empty package name in APK metadata: $file"
  [ -n "$META_VERSION" ] || die "empty package version in APK metadata: $file"
  info "parsed metadata: package=$META_PACKAGE version=$META_VERSION"
}

load_manifest() {
  VENDOR_APK_NAME=""
  VENDOR_APK_SHA256=""
  VENDOR_PACKAGE=""
  VENDOR_VERSION=""
  if [ -f "$MANIFEST" ]; then
    # shellcheck disable=SC1090
    . "$MANIFEST"
  fi
}

require_manifest() {
  local key
  for key in VENDOR_APK_NAME VENDOR_APK_SHA256 VENDOR_PACKAGE VENDOR_VERSION; do
    [ -n "${!key:-}" ] || die "manifest variable $key is empty in $MANIFEST"
  done
}

# Verify file hash and parsed metadata against the loaded manifest.
verify_against_manifest() {
  local file="$1"
  require_manifest
  actual=$(sha256sum "$file" | awk '{print $1}')
  if [ "$actual" != "$VENDOR_APK_SHA256" ]; then
    die "apk sha256 mismatch: expected $VENDOR_APK_SHA256, got $actual (pass --update to stage a new APK)"
  fi
  parse_apk_meta "$file"
  if [ "$META_PACKAGE" != "$VENDOR_PACKAGE" ]; then
    die "manifest package mismatch: manifest has $VENDOR_PACKAGE, APK has $META_PACKAGE"
  fi
  if [ "$META_VERSION" != "$VENDOR_VERSION" ]; then
    die "manifest version mismatch: manifest has $VENDOR_VERSION, APK has $META_VERSION"
  fi
}

# Rewrite known manifest keys in place, preserving comments and unknown keys.
write_manifest() {
  local mode
  MANIFEST_TMP=$(mktemp "${MANIFEST}.XXXXXX")
  trap 'rm -f "${MANIFEST_TMP:-}"' EXIT
  awk -v name="$VENDOR_APK_NAME" -v sha="$VENDOR_APK_SHA256" \
      -v pkg="$VENDOR_PACKAGE" -v ver="$VENDOR_VERSION" '
    /^VENDOR_APK_NAME=/   { print "VENDOR_APK_NAME=\"" name "\""; seen_name=1; next }
    /^VENDOR_APK_SHA256=/ { print "VENDOR_APK_SHA256=\"" sha "\""; seen_sha=1; next }
    /^VENDOR_PACKAGE=/    { print "VENDOR_PACKAGE=\"" pkg "\""; seen_pkg=1; next }
    /^VENDOR_VERSION=/    { print "VENDOR_VERSION=\"" ver "\""; seen_ver=1; next }
    { print }
    END {
      if (!seen_name) print "VENDOR_APK_NAME=\"" name "\""
      if (!seen_sha)  print "VENDOR_APK_SHA256=\"" sha "\""
      if (!seen_pkg)  print "VENDOR_PACKAGE=\"" pkg "\""
      if (!seen_ver)  print "VENDOR_VERSION=\"" ver "\""
    }
  ' "$MANIFEST" > "$MANIFEST_TMP"
  mode=$(stat -c '%a' "$MANIFEST" 2>/dev/null || printf '644')
  chmod "$mode" "$MANIFEST_TMP"
  mv "$MANIFEST_TMP" "$MANIFEST"
  trap - EXIT
}

command -v sha256sum >/dev/null 2>&1 || die "sha256sum not found in PATH"

if [ "$APK_SET" -eq 1 ] && [ "$UPDATE" -eq 1 ]; then
  [ -n "$APK" ] || die "--apk requires a path"
  [ -f "$APK" ] || die "vendor apk not found: $APK"
  parse_apk_meta "$APK"
  actual=$(sha256sum "$APK" | awk '{print $1}')
  load_manifest
  old_apk_name="$VENDOR_APK_NAME"
  VENDOR_APK_NAME=$(basename "$APK")
  mkdir -p "$REPO_ROOT/vendor"
  target="$REPO_ROOT/vendor/$VENDOR_APK_NAME"
  if [ "$(readlink -f "$APK")" != "$(readlink -f "$target")" ]; then
    install -m 0644 "$APK" "$target"
  fi
  VENDOR_APK_SHA256="$actual"
  VENDOR_PACKAGE="$META_PACKAGE"
  VENDOR_VERSION="$META_VERSION"
  [ -f "$MANIFEST" ] || : > "$MANIFEST"
  write_manifest
  info "updated manifest: $MANIFEST"
  if [ -n "$old_apk_name" ] && [ "$old_apk_name" != "$VENDOR_APK_NAME" ]; then
    old_target="$REPO_ROOT/vendor/$old_apk_name"
    if [ -f "$old_target" ]; then
      rm -f -- "$old_target"
      info "removed old vendor apk: $old_target"
    fi
  fi
elif [ "$APK_SET" -eq 1 ]; then
  [ -n "$APK" ] || die "--apk requires a path"
  [ -f "$APK" ] || die "vendor apk not found: $APK"
  [ -f "$MANIFEST" ] || die "missing manifest: $MANIFEST"
  load_manifest
  verify_against_manifest "$APK"
  target="$REPO_ROOT/vendor/$VENDOR_APK_NAME"
  if [ "$(readlink -f "$APK")" != "$(readlink -f "$target")" ]; then
    install -m 0644 "$APK" "$target"
  fi
else
  [ -f "$MANIFEST" ] || die "missing manifest: $MANIFEST"
  load_manifest
  require_manifest
  target="$REPO_ROOT/vendor/$VENDOR_APK_NAME"
  [ -f "$target" ] || die "vendor apk not found: $target"
  verify_against_manifest "$target"
fi

info "apk: $target"
info "sha256: $actual"
info "package: $META_PACKAGE"
info "version: $META_VERSION"
info "next: nix build .#lmproxy"
