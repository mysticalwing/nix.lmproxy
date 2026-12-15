#!/usr/bin/env bash
# Release pipeline for the lmproxy nix package: fetch the vendor OpenWrt 25
# x86_64 APK, validate it against compat.nix, build the Nix package, and
# publish releases with the gh CLI (GH_TOKEN or gh auth required).
#
# Two independent versions are used:
#   - VERSION (repo version) -> package release tag v<VERSION>
#   - VENDOR_VERSION (APK)   -> APK release tag apk-v<VENDOR_VERSION>
# The repository never pins an APK version; publishing an APK release does not
# commit to or modify the git repository.
# Without --publish/--publish-apk the script stops after the local build.
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/.." && pwd)
MANIFEST="$REPO_ROOT/vendor/lmproxy-manifest.env"

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
info() { printf '==> %s\n' "$*"; }

usage() {
  cat <<'USAGE'
Usage: release.sh [options]

Options:
  --url URL           Download the vendor zip archive from URL
  --zip PATH          Use an already downloaded vendor zip archive
  --apk PATH          Use an already extracted vendor APK
  --no-build          Skip building the Nix package
  --publish-apk       Publish the vendor APK release under tag
                      apk-v<VENDOR_VERSION> (uploads APK and manifest)
  --publish           Publish the package release under tag v<REPO_VERSION>
                      (uploads tarball and manifest; also ensures the APK
                      release exists)
  --repo OWNER/REPO   GitHub repository for gh (default: $GITHUB_REPOSITORY)
  --work-dir DIR      Directory for downloads/artifacts (default: .vendor/)
  -h, --help          Show this help

Without --url/--zip/--apk, the existing vendor/ APK and manifest are verified
and built. With --url/--zip/--apk, the APK is staged and the local release
manifest updated with scripts/stage-vendor.sh --update before building.

Examples:
  scripts/release.sh --url "$VENDOR_URL"
  scripts/release.sh --zip ~/Downloads/lmapp-openwrt-speed.zip
  scripts/release.sh --url "$VENDOR_URL" --publish-apk
  scripts/release.sh --apk vendor/lmygfbapp-openwrt-speed-25.12-*.apk --publish
  scripts/release.sh --no-build
USAGE
}

VENDOR_URL=""
ZIP_PATH=""
APK_PATH=""
BUILD=1
PUBLISH=0
PUBLISH_APK=0
REPO="${GITHUB_REPOSITORY:-}"
WORK_DIR="$REPO_ROOT/.vendor"

while [ $# -gt 0 ]; do
  case "$1" in
    --url)
      [ $# -ge 2 ] || die "--url requires a value"
      VENDOR_URL="$2"
      shift 2
      ;;
    --zip)
      [ $# -ge 2 ] || die "--zip requires a path"
      ZIP_PATH="$2"
      shift 2
      ;;
    --apk)
      [ $# -ge 2 ] || die "--apk requires a path"
      APK_PATH="$2"
      shift 2
      ;;
    --no-build) BUILD=0; shift ;;
    --publish) PUBLISH=1; shift ;;
    --publish-apk) PUBLISH_APK=1; shift ;;
    --repo)
      [ $# -ge 2 ] || die "--repo requires a value"
      REPO="$2"
      shift 2
      ;;
    --work-dir)
      [ $# -ge 2 ] || die "--work-dir requires a path"
      WORK_DIR="$2"
      shift 2
      ;;
    -h | --help) usage; exit 0 ;;
    *) die "unknown option: $1" ;;
  esac
done

input_count=0
[ -n "$VENDOR_URL" ] && input_count=$((input_count + 1))
[ -n "$ZIP_PATH" ] && input_count=$((input_count + 1))
[ -n "$APK_PATH" ] && input_count=$((input_count + 1))
[ "$input_count" -le 1 ] || die "--url, --zip and --apk are mutually exclusive"

mkdir -p "$WORK_DIR"
WORK_DIR=$(cd "$WORK_DIR" && pwd)

if [ -n "$ZIP_PATH" ]; then
  [ -f "$ZIP_PATH" ] || die "vendor zip not found: $ZIP_PATH"
  ZIP_PATH=$(readlink -f "$ZIP_PATH")
fi
if [ -n "$APK_PATH" ]; then
  [ -f "$APK_PATH" ] || die "vendor apk not found: $APK_PATH"
  APK_PATH=$(readlink -f "$APK_PATH")
fi

if [ -n "$VENDOR_URL" ] || [ -n "$ZIP_PATH" ]; then
  command -v python3 >/dev/null 2>&1 || die "python3 not found in PATH"
  fetch_output="$WORK_DIR/fetch-output.txt"
  : > "$fetch_output"
  fetch_args=()
  if [ -n "$VENDOR_URL" ]; then
    fetch_args=(--url "$VENDOR_URL")
  else
    fetch_args=(--zip "$ZIP_PATH")
  fi
  python3 "$SCRIPT_DIR/fetch-vendor-apk.py" \
    "${fetch_args[@]}" \
    --out-dir "$WORK_DIR" \
    --github-output "$fetch_output"
  APK_PATH=$(sed -n 's/^path=//p' "$fetch_output")
  rm -f "$fetch_output"
  [ -n "$APK_PATH" ] || die "failed to extract vendor APK from archive"
fi

stage_vendor() {
  if [ -n "${APK_TOOL:-}" ]; then
    command -v "$APK_TOOL" >/dev/null 2>&1 \
      || die "APK_TOOL not found: $APK_TOOL"
    "$SCRIPT_DIR/stage-vendor.sh" "$@"
  elif command -v apk >/dev/null 2>&1; then
    "$SCRIPT_DIR/stage-vendor.sh" "$@"
  elif command -v nix >/dev/null 2>&1; then
    nix shell github:NixOS/nixpkgs/nixos-unstable#apk-tools \
      -c "$SCRIPT_DIR/stage-vendor.sh" "$@"
  else
    die "apk-tools not found (install apk-tools or nix)"
  fi
}

if [ -n "$APK_PATH" ]; then
  stage_vendor --apk "$APK_PATH" --update
else
  stage_vendor
fi

[ -f "$MANIFEST" ] || die "missing manifest: $MANIFEST"
set -a
# shellcheck disable=SC1090
. "$MANIFEST"
set +a
VERSION="${VENDOR_VERSION:?VENDOR_VERSION is empty in $MANIFEST}"
APK_NAME="${VENDOR_APK_NAME:?VENDOR_APK_NAME is empty in $MANIFEST}"
APK_TAG="apk-v$VERSION"
STAGED_APK="$REPO_ROOT/vendor/$APK_NAME"
[ -f "$STAGED_APK" ] || die "vendor apk not found: $STAGED_APK"

VERSION_FILE="$REPO_ROOT/VERSION"
[ -f "$VERSION_FILE" ] || die "missing repo version file: $VERSION_FILE"
REPO_VERSION=$(tr -d '[:space:]' < "$VERSION_FILE")
[ -n "$REPO_VERSION" ] || die "repo version is empty in $VERSION_FILE"
PKG_TAG="v$REPO_VERSION"

repo_args=()
if [ -n "$REPO" ]; then
  repo_args=(--repo "$REPO")
fi

# Returns 0 when the immutable APK release already exists, dies when its
# manifest differs from the local APK, and returns 1 when it does not exist.
check_existing_apk_release() {
  gh release view "$APK_TAG" "${repo_args[@]}" >/dev/null 2>&1 || return 1
  local check_dir="$WORK_DIR/existing-apk-release"
  rm -rf "$check_dir"
  mkdir -p "$check_dir"
  if gh release download "$APK_TAG" "${repo_args[@]}" \
      --pattern lmproxy-manifest.env --dir "$check_dir" --clobber >/dev/null 2>&1 \
    && [ -f "$check_dir/lmproxy-manifest.env" ]; then
    if [ "$(cat "$MANIFEST")" != "$(cat "$check_dir/lmproxy-manifest.env")" ]; then
      rm -rf "$check_dir"
      die "APK release $APK_TAG already exists with a different manifest; refusing to overwrite an immutable vendor release"
    fi
  fi
  rm -rf "$check_dir"
  return 0
}

# Scheduled vendor updates rerun on every tick. If the immutable APK release
# already exists with the same manifest, stop before the build step.
if [ "$PUBLISH_APK" -eq 1 ] && [ "$PUBLISH" -eq 0 ] && command -v gh >/dev/null 2>&1 \
  && check_existing_apk_release; then
  info "APK release $APK_TAG already exists with matching manifest; nothing to publish"
  exit 0
fi

if [ "$BUILD" -eq 1 ]; then
  command -v nix >/dev/null 2>&1 || die "nix not found in PATH"
  info "building lmproxy $REPO_VERSION (vendor APK $VERSION)"
  (
    cd "$REPO_ROOT"
    REPO_ROOT="$REPO_ROOT" STAGED_APK="$STAGED_APK" \
      nix build --impure --print-build-logs --expr '
        let
          flake = builtins.getFlake ("path:" + builtins.getEnv "REPO_ROOT");
          pkgs = flake.inputs.nixpkgs.legacyPackages.x86_64-linux;
          apkPath = builtins.getEnv "STAGED_APK";
        in
        flake.lib.mkPackage {
          inherit pkgs;
          vendorApk = builtins.path { path = apkPath; name = "lmproxy-vendor.apk"; };
        }'
  )
fi

info "repo version: $REPO_VERSION"
info "vendor version: $VERSION"
info "apk release tag: $APK_TAG"
info "package release tag: $PKG_TAG"
info "apk: $STAGED_APK"

if [ "$PUBLISH" -eq 1 ] || [ "$PUBLISH_APK" -eq 1 ]; then
  command -v git >/dev/null 2>&1 || die "git not found in PATH"
  command -v gh >/dev/null 2>&1 || die "gh CLI not found in PATH"
  cd "$REPO_ROOT"

  manifest_asset="$WORK_DIR/lmproxy-manifest.env"
  cp "$MANIFEST" "$manifest_asset"

  publish_apk_release() {
    if check_existing_apk_release; then
      info "APK release $APK_TAG already exists, skipping publication"
      return 0
    fi
    if ! git rev-parse -q --verify "refs/tags/$APK_TAG" >/dev/null; then
      git tag -a "$APK_TAG" -m "lmproxy vendor APK $VERSION"
    fi
    info "pushing tag $APK_TAG"
    git push origin "refs/tags/$APK_TAG"
    info "publishing APK release $APK_TAG"
    gh release create "$APK_TAG" "${repo_args[@]}" \
      --title "lmproxy vendor APK $VERSION" \
      --generate-notes \
      "$STAGED_APK" "$manifest_asset"
  }

  if [ "$PUBLISH_APK" -eq 1 ] || [ "$PUBLISH" -eq 1 ]; then
    publish_apk_release
  fi

  if [ "$PUBLISH" -eq 1 ]; then
    if git rev-parse -q --verify "refs/tags/$PKG_TAG" >/dev/null; then
      existing=$(git rev-parse "refs/tags/$PKG_TAG^{commit}")
      current=$(git rev-parse HEAD)
      if [ "$existing" != "$current" ]; then
        die "tag $PKG_TAG already exists on a different commit; bump VERSION and commit"
      fi
    else
      git tag -a "$PKG_TAG" -m "lmproxy $REPO_VERSION (vendor $VERSION)"
    fi
    info "pushing tag $PKG_TAG"
    git push origin "refs/tags/$PKG_TAG"

    archive="$WORK_DIR/nix-lmproxy-$REPO_VERSION.tar.gz"
    # vendor/ is gitignored, so add the manifest and APK to the git archive
    # explicitly; the tarball is a self-contained snapshot for offline builds.
    tar_stage="$WORK_DIR/tarball"
    rm -rf "$tar_stage"
    mkdir -p "$tar_stage/nix-lmproxy-$REPO_VERSION/vendor"
    git archive --format=tar HEAD | tar -x -C "$tar_stage/nix-lmproxy-$REPO_VERSION"
    cp "$MANIFEST" "$tar_stage/nix-lmproxy-$REPO_VERSION/vendor/lmproxy-manifest.env"
    cp "$STAGED_APK" "$tar_stage/nix-lmproxy-$REPO_VERSION/vendor/$APK_NAME"
    tar -czf "$archive" -C "$tar_stage" "nix-lmproxy-$REPO_VERSION"
    rm -rf "$tar_stage"

    if gh release view "$PKG_TAG" "${repo_args[@]}" >/dev/null 2>&1; then
      info "release $PKG_TAG already exists, skipping publication"
    else
      info "publishing package release $PKG_TAG"
      gh release create "$PKG_TAG" "${repo_args[@]}" \
        --title "lmproxy $REPO_VERSION (vendor $VERSION)" \
        --generate-notes \
        "$manifest_asset" "$archive"
    fi
  fi
else
  info "local run complete; rerun with --publish-apk and/or --publish to publish releases"
fi
