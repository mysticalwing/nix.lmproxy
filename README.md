# nix-lmproxy

把厂商 OpenWrt 25.12 的 `lmygfbapp-openwrt-speed-25.12-7.5.1-1796493872.apk`
逆向、解包并封装成 Nix/NixOS 可安装的包和模块，同时提供不依赖 LuCI 的无头控制接口。

## 安装包内容

该文件不是 Android APK，而是 OpenWrt 25.12 的 APK v3 包：

- 外层是 `ADBd` 魔数加 raw deflate，解压后是以 `ADB.` 开头的 ADB 数据库和文件块。
- 包名 `apex-ua-net-lmcl-82bf42b23026`，版本 `7.5.1-r1796494606`，架构 `x86_64`。
- 核心文件：
  - `usr/bin/apex_ua_net_lmcl_82bf42b23026`：64,989,474 字节静态 Go 二进制（Go 1.25.2），
    运行参数 `-apex-openwrt -d /tmp/apex-ua-net-lmcl-82bf42b23026`。
  - `usr/share/apex-ua-net-lmcl-82bf42b23026/geodata/`：固定大小与 SHA-256 的
    `geoip.metadb`、`GeoSite.dat`、`ASN.mmdb`，启动时校验并在运行目录创建只读符号链接。
  - `usr/share/apex-ua-net-lmcl-82bf42b23026/brand.json`：品牌信息。
  - `etc/init.d/apex_ua_net_lmcl_82bf42b23026`：透明代理 nftables/ip rule 脚本。
  - `etc/config/...`、`usr/lib/lua/luci/...`、`www/luci-static/...`：OpenWrt UCI/LuCI 界面；
    NixOS 下不使用 LuCI，由无头 CLI 替代。

仓库不锁定具体 APK 版本，只通过 `compat.nix` 声明兼容要求（包名、服务名以及最低
APK 版本 `minVersion`，等于或高于该版本的 APK 均可使用）。`package.nix` 在解包前用 `apk adbdump`
读取 APK 元数据，校验包名和版本范围。实际使用哪个 APK 由部署配置或 lock 文件决定。

`scripts/stage-vendor.sh` 仍负责校验 APK 并生成本地 `vendor/lmproxy-manifest.env`
（仅作为本地/发布元数据，不纳入 git）：

```bash
# 校验 vendor/ 中现有 APK 的 SHA-256 和解析出的包名/版本是否与 manifest 一致
nix shell nixpkgs#apk-tools -c scripts/stage-vendor.sh

# 校验某个已下载的 APK 是否与 manifest 一致，并放入 vendor/ 期望的位置
nix shell nixpkgs#apk-tools -c scripts/stage-vendor.sh --apk /path/to/vendor.apk

# 准备新版 APK 的本地 manifest 并移除旧的 vendor APK
nix shell nixpkgs#apk-tools -c scripts/stage-vendor.sh --apk /path/to/new.apk --update
```

`vendor/` 整体不纳入 git 仓库（已在 `.gitignore` 中忽略）。

### 两个互不绑定的版本

- **仓库/打包版本**：根目录 `VERSION` 文件（例如 `0.1.0`），即 `package.nix` 的
  `version`，发布 tag 为 `v<REPO_VERSION>`，内容是源码 tarball 和 manifest。
- **厂商 APK 版本**：发布为独立的 `apk-v<VENDOR_VERSION>` Release（不可变），资产为
  厂商 APK 和该 APK 的 `lmproxy-manifest.env`。

改动 `module.nix`、脚本等打包代码时递增 `VERSION` 并触发
`Release lmproxy nix package` 工作流；仅厂商 APK 更新时不需要改动 `VERSION`，也不需要
向主仓库提交任何内容。GitHub Actions 的 `Update lmproxy vendor APK` 工作流每天检查厂商
压缩包：若 APK 版本/哈希变化，只发布新的 `apk-v<VENDOR_VERSION>` Release。

每个部署主机用自己的 lock 文件（默认 `lmproxy-vendor.nix`）记录选中的 APK URL、SHA-256
和版本；APK 更新只改主机上的 lock 文件，然后重建系统。仓库通过 `compat.nix` 决定某个
APK 版本是否可被该版本的打包代码使用。

`Release lmproxy nix package` 生成的源码 tarball `nix-lmproxy-<REPO_VERSION>.tar.gz`
包含仓库文件和打包时选中的 `vendor/{lmproxy-manifest.env,<APK>}`，适合离线分发。

### 本地运行发布流程

工作流中的步骤已拆成脚本，本地可执行同样的流程：

```bash
# 下载厂商压缩包、选择并解压 OpenWrt 25 x86 APK、更新 manifest 并构建（不推送/发布）
scripts/release.sh --url https://dl.pbbapi.jw2399.com/apps/lm/lmapp-openwrt-speed.zip

# 使用已下载的 zip 或已解压的 APK
scripts/release.sh --zip /path/to/vendor.zip
scripts/release.sh --apk /path/to/vendor.apk

# 只校验现有 vendor/ 并构建；--no-build 跳过 nix build
scripts/release.sh
scripts/release.sh --no-build

# 只发布厂商 APK release（apk-v<VENDOR_VERSION>），不提交或修改 git 仓库
scripts/release.sh --url "$VENDOR_URL" --publish-apk

# 发布打包版本 release（v<REPO_VERSION>），需要先递增 VERSION 并提交；
# 同时确保对应的 apk-v Release 存在
scripts/release.sh --publish
```

`release.sh` 会在需要时通过 `nix shell github:NixOS/nixpkgs/nixos-unstable#apk-tools` 自动调用
`scripts/stage-vendor.sh`；构建通过 `flake.lib.mkPackage` 传入本地 APK。下载的压缩包、APK
和发布产物默认放在仓库的 `.vendor/`（已加入 `.gitignore`），可用 `--work-dir` 覆盖。发布需要
`gh` 已登录或设置 `GH_TOKEN`，并可通过 `--repo OWNER/REPO` 指定仓库。只提取 APK 可单独运行
（默认也输出到 `.vendor/`）：

```bash
scripts/fetch-vendor-apk.py --url URL
scripts/fetch-vendor-apk.py --zip /path/to/vendor.zip
```

## 运行时逆向结论

二进制硬编码且 NixOS 必须满足：

1. `/tmp/apex-ua-net-lmcl-82bf42b23026` 必须是 tmpfs 上的 root 0700 目录，
   control socket 为 `/tmp/apex-ua-net-lmcl-82bf42b23026/control.sock`（root only）。
2. `/usr/share/apex-ua-net-lmcl-82bf42b23026/geodata/` 必须存在且内容与包内一致。
3. `ProtectProcess` 设置 `RLIMIT_CORE=0` 与 `PR_SET_DUMPABLE=0`；`CheckMemoryPolicy`
   拒绝磁盘 swap 和带 `backing_dev` 回写的 zram；`CheckRuntimeDirectory` 检查 tmpfs。
4. 防火墙通过硬编码的 `/etc/init.d/apex_ua_net_lmcl_82bf42b23026 firewall|clear_firewall`
   调用：使用 `uci` 读取 LAN 设备和端口，`command -v fw4` 探测能力，写入
   `table inet apex_apex_ua_net_lmcl_82bf42b23026`、`fwmark 0xf2988a`、
   `table 15898762`、`pref 19762`。所有权锁目录为 `/tmp/apex-transparent-owner`。
5. 加密 OSS 地址缓存写入 `/etc/apex_ua_net_lmcl_82bf42b23026/oss-addresses.v1`。
6. 控制接口为 HTTP/1.0 over Unix socket，POST `/<action>` JSON；动作包括
   `state`、`branding`、`diagnostics`、`login`、`logout`、`start`、`stop`、`refresh`、
   `account`、`mode`、`settings`、`select`、`delay`、`diagnose`、`ipv6`、`sync_clock`。
   异步动作返回 `{"ok":true,"pending":true,"job":N}`，用 `state {"job":N}` 轮询。
7. 登录凭据和订阅只在内存；daemon 重启后必须重新登录。`sync_clock` 会执行
   `date -u -s @<epoch>` 并尝试重启 `/etc/init.d/sysntpd`，因此服务不能用
   `ProtectClock=true` 阻止校时。

## 包

`package.nix` 是标准 `callPackage` 形式，需要调用方提供 `vendorApk`（APK 文件路径或
derivation）；构建时会用 `apk adbdump` 校验其包名和最低版本符合 `compat.nix`，然后安装：

- `bin/lmproxy-ctl`：无头控制 CLI（依赖已包装进 PATH）。
- `libexec/lmproxy/apex_ua_net_lmcl_82bf42b23026`：厂商二进制。
- `etc/init.d/apex_ua_net_lmcl_82bf42b23026`：厂商防火墙脚本。
- `share/apex-ua-net-lmcl-82bf42b23026/{brand.json,geodata}`。
- `share/doc/...`：厂商文档与许可证。

flake 暴露 `lib.mkPackage { pkgs; vendorApk; }` 和
`lib.mkPackageFromSource { pkgs; url; hash; }` 供上层调用。本地也可以直接构建：

```bash
nix-build default.nix --arg vendorApk ./vendor/lmygfbapp-openwrt-speed-25.12-*.apk
```

## 在其他 NixOS 主机上安装

目标机需要是 `x86_64-linux`。仓库不绑定 APK 版本：先为主机生成一个 vendor lock 文件，
再在 NixOS 配置里用 `vendorSource` 引入它。

### 1. 生成 vendor lock 文件

`lmproxy-vendor-lock` 会查询仓库的 `apk-v*` Release，按 `compat.nix` 的包名和最低版本
筛选出最新的兼容 APK，写入 Nix lock 文件（URL、SHA-256、版本、文件名）：

```bash
# 在当前主机生成 /etc/nixos/lmproxy-vendor.nix；默认查询 mysticalwing/nix.lmproxy
nix run github:mysticalwing/nix.lmproxy#lmproxy-vendor-lock -- \
  --lock-file /etc/nixos/lmproxy-vendor.nix

# 或者在仓库目录中运行
nix run .#lmproxy-vendor-lock -- --lock-file /etc/nixos/lmproxy-vendor.nix
```

生成的 lock 文件内容类似：

```nix
{
  version = "7.5.1-r1796494606";
  apkName = "lmygfbapp-openwrt-speed-25.12-7.5.1-1796493872.apk";
  url = "https://github.com/mysticalwing/nix.lmproxy/releases/download/apk-v7.5.1-r1796494606/lmygfbapp-openwrt-speed-25.12-7.5.1-1796493872.apk";
  hash = "2c2977d643c339507296950661d80d53be157f71529cbca9bfa1e33b5009313c";
}
```

### 2. 在 NixOS flake 中引用模块

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    nix-lmproxy = {
      url = "github:mysticalwing/nix.lmproxy";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { self, nixpkgs, nix-lmproxy, ... }: {
    nixosConfigurations.myhost = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        ./configuration.nix
        nix-lmproxy.nixosModules.default
        {
          services.lmproxy = {
            enable = true;
            # lock 文件需位于 flake 源内（若 /etc/nixos 是 git 仓库需先 git add）
            vendorSource = import ./lmproxy-vendor.nix;
          };
        }
      ];
    };
  };
}
```

也可以不用锁文件，直接传 `services.lmproxy.vendorPackage = ./path/to/vendor.apk;` 或
`services.lmproxy.package = <预构建包>;`；也可以下载打包 Release 中的
`nix-lmproxy-<REPO_VERSION>.tar.gz`（已包含 `vendor/` 下的 manifest 与 APK），解压后用
`path:/path/to/nix-lmproxy` 作为本地 flake 输入，适合离线或内网环境。

### 厂商 APK 更新后自动升级路由系统

厂商更新 APK 后，`Update lmproxy vendor APK` 工作流只发布新的 `apk-v...` Release，
不改动主仓库代码版本。启用模块的 `autoUpdate` 后，主机定时任务会查询所有 `apk-v*`
Release，按 `compat.nix` 选择最新的兼容版本，更新 lock 文件并执行 `nixos-rebuild switch`：

```nix
services.lmproxy = {
  enable = true;
  vendorSource = import ./lmproxy-vendor.nix;
  autoUpdate = {
    enable = true;
    flake = "/etc/nixos";          # 导入 nix-lmproxy 的系统配置 flake
    hostname = "myhost";           # nixosConfigurations.<hostname>
    # lockFile 默认是 <flake>/lmproxy-vendor.nix
    repo = "mysticalwing/nix.lmproxy";
    dates = "daily";
  };
};
```

手动更新时也可以重新运行 `lmproxy-vendor-lock`，然后执行
`sudo nixos-rebuild switch --flake /etc/nixos#myhost`。

## NixOS 模块

```nix
{
  imports = [ inputs.nix-lmproxy.nixosModules.default ];

  services.lmproxy = {
    enable = true;
    # 可选：默认只监听回环；设为 true 才监听所有接口
    allowLan = false;
    # 可选：自动重登并在 daemon 重启/机器重启后恢复代理
    accountFile = "/run/secrets/lmproxy-account.json";
    # 可选：恢复某个分组的节点选择
    preferredGroup = "故障转移";
    selectorGroup = "🚀 节点选择";
  };
}
```

模块只暴露厂商的 HTTP/SOCKS mixed 端口（默认 `127.0.0.1:53660`），不写任何
nftables/ip rule，也不启用透明代理或 DNS 劫持。上游分流交给本机规则代理（例如
mihomo）：mihomo 的 SOCKS5/HTTP 出站指向 `127.0.0.1:53660` 即可。

`accountFile` 是 JSON 文件，内容形如 `{"email":"...","password":"..."}`，权限建议 0600。
它只由 `lmproxy-session` 单元读取并通过 `curl --data-binary @file` 发送，不进入进程参数或
Nix store。

模块负责：

- `boot.tmp.useTmpfs = true`；
- `/etc/rc.common`、`/etc/init.d/<svc>` 及 PATH 中的 `uci`/`fw4` OpenWrt shim
  （透明代理和 DNS 劫持恒为关闭，厂商防火墙钩子为空操作）；
- `/usr/share/apex-ua-net-lmcl-82bf42b23026` 符号链接和 `/etc/apex_ua_net_lmcl_82bf42b23026` 目录；
- `lmproxy.service`（资源限制、崩溃重启）；
- `lmproxy-health.timer`（30 秒探活，无响应时重启）；
- 设置 `accountFile` 时提供 `lmproxy-session.timer`（登录丢失后自动重登并启动代理）；
- 启用 `autoUpdate` 时提供 `lmproxy-vendor-update.timer`（解析最新兼容 APK、更新 lock 文件并重建系统）。

如果要让 LAN 设备直接使用 `mixedPort`，设置 `allowLan = true` 并在 NixOS 防火墙中显式
放行该端口；只给本机 mihomo 用则保持默认回环监听即可。

模块不内置默认 APK；需要设置 `services.lmproxy.vendorSource`（URL + SHA-256，通常来自
`lmproxy-vendor.nix`）、`services.lmproxy.vendorPackage`（本地 APK/derivation）或
`services.lmproxy.package`（预构建包）三者之一。

## 无头操作

服务启动后，以 root 使用 `lmproxy-ctl`：

```bash
sudo lmproxy-ctl state
sudo lmproxy-ctl branding
sudo lmproxy-ctl login /run/secrets/lmproxy-account.json
sudo lmproxy-ctl start
sudo lmproxy-ctl account
sudo lmproxy-ctl refresh
sudo lmproxy-ctl mode global
sudo lmproxy-ctl select <node-id>
sudo lmproxy-ctl delay <node-id>
sudo lmproxy-ctl diagnose <node-id>
sudo lmproxy-ctl diagnostics
sudo lmproxy-ctl settings '{"allow_lan":false}'
sudo lmproxy-ctl ipv6 off
sudo lmproxy-ctl sync_clock
sudo lmproxy-ctl stop
sudo lmproxy-ctl logout
```

`login` 只接受文件或 stdin（`-`），密码不会出现在命令行参数中。长操作会自动轮询 job 并打印
最终 JSON；`raw <action> [json]` 和 `job <id>` 用于调试或未封装动作。

## 注意

- 需要无磁盘 swap（普通不带回写的 zram 可用）；否则启动直接报内存安全策略错误。
- 模块恒为显式 mixed 端口模式：厂商的 IPv4 fw4/nftables 透明代理和 DNS 劫持脚本仍安装，
  但通过 UCI shim 强制关闭，不会写防火墙规则。
- 二进制为预构建 x86_64 静态 Go 程序，包不重新编译它；包版本来自仓库根目录 `VERSION`，
  兼容的 APK 包名和最低版本来自 `compat.nix`。实际 APK 版本由部署侧 `vendorSource` /
  lock 文件决定；厂商发布新 APK 只需发布新的 `apk-v<VENDOR_VERSION>` Release，主机更新
  lock 后重建即可，无需修改仓库代码或 `VERSION`。
