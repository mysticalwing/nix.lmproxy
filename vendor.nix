# Obsolete: the repository no longer reads a vendor manifest or pins an APK.
# Compatibility requirements live in compat.nix; pass vendorApk explicitly to
# package.nix (or lib.mkPackage).
throw "vendor.nix is obsolete; use compat.nix and package.nix { vendorApk = ...; }"
