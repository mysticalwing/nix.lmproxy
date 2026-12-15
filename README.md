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

哈希、包名和版本记录在 `vendor/lmproxy-manifest.env`，原始 APK 放在 `vendor/` 下。
`package.nix`、`flake.nix` 和 `default.nix` 都从 manifest 读取 APK 文件名和版本号，
不在 Nix 表达式里硬编码。

`scripts/stage-vendor.sh` 负责保持 manifest 与 APK 一致：

```bash
# 校验 vendor/ 中现有 APK 的 SHA-256 和解析出的包名/版本是否与 manifest 一致
nix shell nixpkgs#apk-tools -c scripts/stage-vendor.sh

# 校验某个已下载的 APK 是否与 manifest 一致，并放入 vendor/ 期望的位置
nix shell nixpkgs#apk-tools -c scripts/stage-vendor.sh --apk /path/to/vendor.apk

# 升级到新版 APK：自动解析元数据，更新 manifest 并移除旧的 vendor APK
nix shell nixpkgs#apk-tools -c scripts/stage-vendor.sh --apk /path/to/new.apk --update
```

脚本通过 `apk adbdump` 读取 APK 的 `info.name` / `info.version`，并写回
`VENDOR_PACKAGE` / `VENDOR_VERSION`；`--update` 还会更新 `VENDOR_APK_NAME`（取输入文件的
basename，请保留厂商文件名）和 `VENDOR_APK_SHA256`。若 `apk` 不在 PATH 中，可用
`APK_TOOL=/path/to/apk` 指定。升级后 `package.nix` 的实际包名、服务名和版本号都来自
manifest。
`vendor/` 不纳入 git 仓库（已在 `.gitignore` 中忽略）；本地构建前先执行
`git add -f vendor/` 使 flake 源包含 manifest 与 APK。也可以在 GitHub Actions
手动触发 `Release lmproxy nix package` 工作流，自动下载并选择 OpenWrt 25 x86
安装包、更新 nixpkg，并通过 Release 发布。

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

# 创建并推送版本 tag，上传 APK/manifest/源码包创建 GitHub Release
scripts/release.sh --zip /path/to/vendor.zip --publish
```

`release.sh` 会在需要时通过 `nix shell github:NixOS/nixpkgs/nixos-unstable#apk-tools` 自动调用
`scripts/stage-vendor.sh`，并在构建前自动 `git add -f -A vendor`。下载的压缩包、APK 和发布
产物默认放在仓库的 `.vendor/`（已加入 `.gitignore`），可用 `--work-dir` 覆盖。`--publish` 需要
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

`package.nix` 是标准 `callPackage` 形式，默认使用 `vendor/` 下的 APK，安装：

- `bin/lmproxy-ctl`：无头控制 CLI（依赖已包装进 PATH）。
- `libexec/lmproxy/apex_ua_net_lmcl_82bf42b23026`：厂商二进制。
- `etc/init.d/apex_ua_net_lmcl_82bf42b23026`：厂商防火墙脚本。
- `share/apex-ua-net-lmcl-82bf42b23026/{brand.json,geodata}`。
- `share/doc/...`：厂商文档与许可证。

```bash
nix build .#lmproxy
```

或在 NixOS overlay 中使用 `lmproxy`。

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
- 设置 `accountFile` 时提供 `lmproxy-session.timer`（登录丢失后自动重登并启动代理）。

如果要让 LAN 设备直接使用 `mixedPort`，设置 `allowLan = true` 并在 NixOS 防火墙中显式
放行该端口；只给本机 mihomo 用则保持默认回环监听即可。

如果使用仓库里的 flake 模块，默认 `vendorPackage` 指向 `vendor/` 中已校验的 APK；也可以
在 host 配置中覆盖 `services.lmproxy.package` 为预构建包，或覆盖 `vendorPackage`。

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
- 二进制为预构建 x86_64 静态 Go 程序，包不重新编译它；升级时运行
  `scripts/stage-vendor.sh --apk <新 APK> --update`，脚本会自动解析元数据并更新
  `vendor/lmproxy-manifest.env` 中的文件名、SHA-256、包名和版本号。
