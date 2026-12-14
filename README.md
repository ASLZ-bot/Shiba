# Pixel 8 (`shiba`) GKI Kernel Builder

面向 **Google Pixel 8（`shiba` / Tensor G3 `zuma`）** 的纯 **GKI 2.0（`android14-6.1`，KMI `android14-11`，4 KB 页大小）** GitHub Actions 自动化编译仓库。

## 集成特性

- **SukiSU Nova**（`builtin-new` 分支，支持 SUSFS v2.4.0 内联 Hook 与 `CONFIG_KPM=y` 动态内核补丁模块）
- **SUSFS**（`simonpunk/susfs4ksu` `gki-android14-6.1`，自动隐藏挂载、路径、符号、`uname`、maps、priority UID 等）
- **Baseband-guard（BBG）**（`vc-teahouse/Baseband-guard` LSM，拦截对基带与关键分区的未授权写入）
- **Re-Kernel**（`Sakion-Team/Re-Kernel`，配合 NoActive / Scene 等墓碑方案压后台省电控温）
- **TCP BBR + FQ**：默认启用 `bbr` 拥塞控制与原生 `fq` 队列（`CONFIG_NET_SCH_DEFAULT=y` + `CONFIG_DEFAULT_FQ=y`），配合原厂已开启的 `iptables` TPROXY 支持本机透明代理
- **隐蔽版本与构建标识**：固定 `build-user@build-host` 抹除 GitHub Runner 痕迹，移除 `-dirty` / `+` 后缀；支持留空对齐官方 `6.1.xxx-android14-11-g<sha>`，或填写 `custom_suffix` 自定义后缀（可再配合 SUSFS `Spoof uname` 伪装）
- **配套调优模块**（`shiba-zram-bbr-module.zip`）：开机无损切换 ZRAM 为 `lz4`（可在 `/data/adb/shiba-tuning.conf` 中改为 `zstd`）并兜底确保 BBR + FQ 生效

## KMI 安全约束（为何未开启 `NF_TABLES` 与 `lz4kd`）

- **`CONFIG_NF_TABLES`**：在 `android14-6.1`（`CONFIG_MODVERSIONS=y`）下开启会改变 `struct net` 布局并破坏 KMI ABI，导致 Pixel 8 `vendor_dlkm` 网络/基带驱动加载失败；原厂已内置 `CONFIG_NETFILTER_XT_TARGET_TPROXY=y` 与 `CONFIG_NETFILTER_XT_MATCH_SOCKET=y`，直接使用 `iptables` TPROXY 即可零风险跑透明代理。
- **`CONFIG_ZRAM=m`**：原厂 `zram.ko` 位于 `system_dlkm` 分区，保持 `CONFIG_ZRAM=m` 不破坏模块兼容，开机通过配套模块切至原厂内核已内置的 **`lz4`**（流畅优先）或 **`zstd`**（压缩率优先）。

## 触发构建

1. 每次月度系统更新后，先核对 [config/avb.env](config/avb.env) 中的 `AVB_OS_VERSION`、`AVB_SECURITY_PATCH`、`AVB_FINGERPRINT` 与手机当前固件一致（Pixel 8 Android 17 KeyMint 会校验 AVB 补丁日期与回滚索引）。
2. 打开仓库的 **Actions** -> **Build Pixel 8 (shiba) GKI Kernel** -> **Run workflow**。
3. 默认参数已针对 Pixel 8 Android 17（`CP4A` / `android14-6.1` KMI 11）验证通过：
   - `kernel_branch`: `android14-6.1-2026-12`
   - `sukisu_branch`: `builtin-new`
   - `enable_susfs` / `enable_bbg` / `enable_rekernel` / `enable_bbr`: `true`
   - `enable_kpm`: `false`（实测 `patch_linux` 在 Pixel 8 pKVM + kCFI 下会触发 `APC Watchdog Early`，默认关闭以确保稳定开机）
   - `custom_suffix`: 可选自定义后缀（追加在 `-android14-11-` 后，如填 `Shiba` 得到 `6.1.182-android14-11-Shiba`；留空则保持官方 `-g<sha>`，LTO 固定为对齐原厂的 `CONFIG_LTO_NONE=y`）
   - `dry_run`: 可先勾 `true` 快速验证补丁与 `.config`（约 1–2 分钟），确认无误再正式编译（热 `ccache` + 精简清理约 5–8 分钟）。
3. 编译完成后产物会上传至 **Artifacts** 及 **Releases**：
   - `boot-shiba-*.img`：Pixel 8 Header v4 内核镜像（LZ4-legacy 压缩），可直接 Fastboot 刷入
   - `AnyKernel3-shiba-*.zip`：适用于 Kernel Flasher / Horizon Kernel Flasher
   - `shiba-zram-bbr-module.zip`：可选 ZRAM (`lz4`) + BBR 调优模块
   - `Image` / `Image.lz4` / `SHA256SUMS.txt` / `build-info.txt`

## 刷入与回滚

### 首次刷入（Fastboot）
```bash
adb reboot bootloader
fastboot flash boot boot-shiba-6.1.xxx-android14-11.img
fastboot reboot
```

### 后续更新（已有 Root）
直接在 **Kernel Flasher** 或 **Horizon Kernel Flasher** 中刷入 `AnyKernel3-shiba-*.zip`。

### 紧急回滚
如遇任何异常，进入 Bootloader 刷回官方底包里的原始 `boot.img` 即可恢复：
```bash
fastboot flash boot <官方原版 boot.img>
fastboot reboot
```

## 刷完后建议配置

1. 安装 **SukiSU Nova Manager**（来自 [SukiSU-Nova/SukiSU-Nova Releases](https://github.com/SukiSU-Nova/SukiSU-Nova/releases)），确认内核、KPM、SUSFS 状态均正常。
2. 在 SUSFS 规则中将 `/proc/rekernel` 加入隐藏路径，降低风控检测面。
3. （可选）刷入 `shiba-zram-bbr-module.zip` 启用 `lz4` ZRAM 与 BBR；如需切换 `zstd` 或调整大小，编辑 `/data/adb/shiba-tuning.conf` 后重启即可。
