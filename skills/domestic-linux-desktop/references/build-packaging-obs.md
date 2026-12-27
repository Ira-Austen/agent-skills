# 渲染策略、`GLIBC <= 2.28` 构建、打包与可观测性

## 目录

1. [图形渲染策略（国产 GPU 驱动避坑）](#1-图形渲染策略国产-gpu-驱动避坑)
2. [`GLIBC <= 2.28`、依赖卫生与多架构（含 LoongArch ABI）](#2-glibc--228依赖卫生与多架构含-loongarch-abi)
3. [打包与交付规范（`.deb` 首选 vs 便携包）](#3-打包与交付规范deb-首选-vs-便携包)
4. [可观测性、配置/日志目录与崩溃取证](#4-可观测性配置日志目录与崩溃取证)

---

## 1. 图形渲染策略（国产 GPU 驱动避坑）

国产平台常见飞腾、兆芯、龙芯集显及景嘉微、摩尔线程等显卡，其 OpenGL / Vulkan / EGL 驱动版本参差不齐，极易出现**黑屏、花屏、字体撕裂或启动即段错误**。按应用负载选择策略，**不要一刀切**：

| 应用类型 | 默认渲染策略 | 覆盖开关 |
| :--- | :--- | :--- |
| **表单 / 工具 / 后台监控类**（UI 简单、重稳定性） | **默认纯 CPU 软渲染**（零 GPU 驱动依赖）：<br>• Rust/Slint：`winit` + `software`（`SLINT_BACKEND=winit-software`）<br>• Electron：`--disable-gpu` / `app.disableHardwareAcceleration()`<br>• Qt：`QT_QUICK_BACKEND=software` 或 `LIBGL_ALWAYS_SOFTWARE=1` | 保留 `--gpu-render` 显式尝鲜开关 |
| **图形 / 画布 / PDF/CAD / 音视频类**（重帧率） | **GPU 探测 + 崩溃标记自动降级**：<br>启动前写入 `gpu-init.marker` 并在首帧成功渲染后清除；若下次启动检测到未清除的 marker，自动降级软渲染并提示用户 | 保留 `--software-render` 与 `--gpu-render` 手动开关 |

---

## 2. `GLIBC <= 2.28`、依赖卫生与多架构（含 LoongArch ABI）

### 目标系统基线
- **统信 UOS 20（基于 Debian 10）**：`glibc 2.28`、`libstdc++` `GLIBCXX_3.4.25`。
- **银河麒麟 V10 SP1（基于 Ubuntu 20.04 等分支）**：常见 `glibc 2.31`。
- **红线**：严禁直接把 Ubuntu 22.04（`glibc 2.35`）或 Ubuntu 24.04（`glibc 2.39`）CI Runner 上编译出的动态链接二进制分发给国产桌面，启动必报 `GLIBC_2.34 not found`。

### 工具链选型（按技术栈匹配）

| 项目类型 | 推荐构建工具链 | 说明 |
| :--- | :--- | :--- |
| **纯 Rust / 轻 C 依赖** | **`cargo-zigbuild`**（如 `--target aarch64-unknown-linux-gnu.2.28`） | 快速跨架构编译并锁定 glibc 符号上限 |
| **C / C++ / Qt / Electron / Skia / 重 C 绑定 Rust** | **`debian:10` (buster) 或 `manylinux_2_28` 容器** | 同时天然锁定 `GLIBC <= 2.28` **与** `GLIBCXX <= 3.4.25`，避免 Zig 链接复杂 C++ 运行时踩坑 |
| **无头特权 helper / CLI 工具** | **`musl` 静态链接**（如 `x86_64/aarch64-unknown-linux-musl`） | 零动态库依赖，跨发行版即拷即跑 |

### 依赖卫生（减少编译期 C 动态库）
能用纯协议或运行时按需加载就不要编译期硬链接系统 `.so`：
- X11 / D-Bus：纯 Rust 可选 `x11rb` / `zbus`（零 `libX11`/`libdbus-1` 编译期依赖）。
- 硬件热插拔：直接订阅 **UDisks2 D-Bus 信号**，免去 `libudev` 依赖。
- TLS / 加密：优先 `rustls` 或静态 vendored，避免主机 OpenSSL `1.1` vs `3.0` 不兼容。
- 字体/对话框：`fontconfig` 优先 `fontconfig-dlopen`；GTK 文件框在隔离子进程中 `dlopen("libgtk-3.so.0")`。

### LoongArch64（龙芯）ABI 与包架构名警告
> [!CAUTION]
> **LoongArch64 存在二进制不兼容的两套世界**：
> - **新世界（ABI 2.0）**：上游 Linux、`loongarch64-unknown-linux-gnu` 工具链、新版麒麟/UOS/Debian 13；动态链接器通常为 `/lib64/ld-linux-loongarch-lp64d.so.1`。
> - **旧世界（ABI 1.0）**：早期银河麒麟 V10 与统信 UOS 20（龙芯 3A5000 常见）；动态链接器通常为 `/lib64/ld.so.1`。
>
> **打包分发前务必先在目标机确认加载器与 `dpkg --print-architecture`**（不同系统可能为 `loongarch64` 或 `loong64`），切勿把新世界产物默认发给旧世界机器（会直接报 `cannot execute binary file` 或找不到 loader）。

### Electron / Qt 与便携包高频补充坑
- **全目录 ELF 扫描**：除了主二进制，Electron 的 `.node` 原生扩展（确认位于 `app.asar.unpacked/`）和 Qt 插件 `.so` 同样会引入 `GLIBC_2.34+`（glibc 2.34 合并 `libpthread`/`libdl`/`librt`，即使没用新 API 也会触发重版本化），CI 必须递归扫描全目录。
- **Electron `chrome-sandbox` 权限**：便携 `.tar.gz` 解压后若 `chrome-sandbox` 丢失 `root:root 4755` SUID 位，会触发 `FATAL:setuid_sandbox_host` / `SIGTRAP` 无声闪退（`.deb` `postinst` 应显式 `chown root:root && chmod 4755`）。
- **Windows 解压破坏软链与权限**：交付说明应明确禁止在 Windows 下解压 `.tar.gz` 再拷入 Linux，也不要解压到 `noexec`/FAT32/NTFS 分区。

### CI 强制门禁
每次发布构建后对所有架构二进制运行 [scripts/check-glibc-deps.sh](../scripts/check-glibc-deps.sh)：

```bash
bash check-glibc-deps.sh dist/my-app-aarch64 2.28 3.4.25
```

该脚本自动检查 ELF 架构/LoongArch 加载器、`NEEDED` 动态库（对 `libgtk` / `libQt` / `libudev` / `libssl` / `libGL` / `libvulkan` 等非基线依赖输出 **`WARN:`** 供 CI 白名单复核），并校验最高 `GLIBC_*` 与 `GLIBCXX_*` 符号版本不超过阈值，超限即退出 `1` 阻断发布。

---

## 3. 打包与交付规范（`.deb` 首选 vs 便携包）

### `.deb` 标准包（首选，麒麟 / UOS 均为 dpkg 系）
推荐目录布局：
- 程序主体：`/usr/bin/<app>` 或 `/opt/<app>/`（带 `/usr/bin/<app>` 启动脚本/软链）
- 桌面入口：`/usr/share/applications/<app_id>.desktop`（含 `StartupWMClass=<app_id>`、`Icon=<app_id>`、`Name[zh_CN]=`）
- 多尺寸图标：`/usr/share/icons/hicolor/{16x16,22x22,24x24,32x32,48x48,64x64,128x128,scalable}/apps/<app_id>.{png,svg}`
- Polkit 策略（如有无头 helper）：`/usr/share/polkit-1/actions/<reverse.domain>.policy`
- 维护脚本 `postinst` / `postrm`：执行 `update-desktop-database -q /usr/share/applications || true` 与 `gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor || true`。

### 便携压缩包（仅作为补充或免安装测试交付）
- 压缩包与解压顶层目录**统一带版本号**（如 `<app>-v1.2.3-linux-aarch64.tar.gz` 解压为 `<app>-v1.2.3-linux-aarch64/`），防止多版本测试混淆。
- 内含 `run.sh`（启动入口与必要环境变量）、`PORTABLE.txt`（便携模式显式标记）与 `SHA256SUMS.txt`。
- 若包含运行时图标/桌面条目兜底，务必遵循 `display-window-icon.md`：只写入固定 `~/.local/share/icons/hicolor/...` 目录且不覆写已安装 `.desktop`。

---

## 4. 可观测性、配置/日志目录与崩溃取证

绝不让双击桌面图标的 GUI 闪退变成“黑盒”。

1. **配置与日志目录（区分便携模式与标准安装）**
   - **便携模式**：仅当存在显式标记文件（如 `PORTABLE.txt`）且应用目录可写时，将配置与日志落在 `<app_root>/`（自动识别 `<app_root>/bin/<app>` 结构）。
   - **标准安装（默认）**：遵循 XDG Base Directory 规范——配置放 `$XDG_CONFIG_HOME/<app>`（回退 `~/.config/<app>`），日志与运行状态放 `$XDG_STATE_HOME/<app>`（回退 `~/.local/state/<app>`，再回退 `/tmp`）。

2. **必打的启动环境指纹日志**
   启动第一时间写入：应用版本、构建目标架构、`DISPLAY`/`WAYLAND_DISPLAY`/`XDG_SESSION_TYPE`/`XDG_CURRENT_DESKTOP`、最终选择的显示后端与底层窗口句柄（如 `x11_window_id=0x...`）、渲染后端（GPU/Software）、图标/桌面文件与日志路径。

3. **崩溃捕获与日志轮转**
   - 单日志文件上限轮转（如 `2 MiB` 保留 `.1`）。
   - 注册全局 panic / `uncaughtException` / `unhandledRejection` / 致命信号捕获，落盘线程名、位置、错误信息与 backtrace 到主日志并覆盖写 `<app>-last-error.log`。
   - 提供持久化 4 级日志开关（`error`/`warn`/`info`/`debug`），优先级：`--debug`/`-v` → 环境变量（如 `APP_LOG`/`RUST_LOG`） → 配置文件 → 默认 `info`（`error` 与崩溃始终记录）。

4. **设置页辅助与严格脱敏**
   - 在设置/关于页展示日志路径并提供「打开日志」「打开所在目录」按钮。
   - **严禁记录明文口令、私钥、Token**（例如仅记录 `has_password=true/false`）。
