# Compatibility requirements for vendor OpenWrt APKs accepted by this package.
# The repository does not pin a specific APK version; deployments select a
# concrete APK (URL + SHA-256) whose metadata must satisfy these constraints.
{
  package = "apex-ua-net-lmcl-82bf42b23026";
  service = "apex_ua_net_lmcl_82bf42b23026";
  system = "x86_64-linux";

  # Minimum compatible vendor APK base version. The base version is the APK
  # info.version before "-r..." (for example "7.5.1" from
  # "7.5.1-r1796494606"). Newer versions are accepted.
  minVersion = "7.5.0";
}
