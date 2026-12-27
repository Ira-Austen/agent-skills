---
name: domestic-linux-desktop
description: >-
  Compatibility, architecture, debugging, and packaging guide for Linux desktop apps targeting Chinese domestic OSes (Kylin / 银河麒麟 V10 SP1 / openKylin / UKUI and UnionTech UOS / 统信 UOS 20 / DDE) across x86_64, aarch64, and loongarch64 — including Windows-first + GitHub Actions CI workflows without local Kylin/UOS hardware (Debian 10 Xvfb smoke tests, bundle gates, WSL2/WSLg, openKylin/Deepin VMs). Use whenever designing, adapting, debugging, or packaging desktop apps (general Linux GUI plus Rust/Slint/winit specifics) for Kylin, UOS, or Xinchuang (信创): missing taskbar entries/icons, Wayland vs X11 drag-and-drop, tray menu/icon bugs, cascading file dialogs, dark-mode titlebars, pkexec/Polkit, UOS Developer Mode, zombie sockets, GPU crashes, or GLIBC 2.28 cross-arch releases.
---

# 国产 Linux 桌面适配与避坑指南（银河麒麟 / 统信 UOS）

用于设计、适配、排障和打包面向**银河麒麟 V10 SP1（UKUI / `ukui-wayland` / `ukui-kwin`）**、**openKylin** 与 **统信 UOS 20（DDE / `deepin-kwin` / X11）**的 Linux 桌面应用（通用跨技术栈 + Rust / Slint / `winit` 专项注解）。

本指南严格区分**环境真坑（必须规避）**、**跨项目推荐最佳实践（首选）**与**历史遗留妥协方案（仅受限时参考）**。

---

## 一、核心心智模型：四重叠加差异

国产信创桌面的兼容问题通常来自以下四个维度的叠加，而非单一库 Bug：

1. **显示协议分裂**：UOS 20 与旧版麒麟多为 X11，而银河麒麟 V10 SP1 默认运行在 `ukui-wayland`（`ukui-kwin-wayland`）。窗口身份匹配、图标传输、拖拽与顶层弹窗定位机制截然不同。
2. **厂商定制桌面组件**：`ukui-panel`、`ukui-kwin`、`libdbusmenu-qt5 2kylin`、`dde-dock`、`deepin-kwin` 包含大量私有逻辑（固定图标尺寸、内存缓存不实时刷新、标题栏配色字段与反白阈值等）。
3. **提权与安全边界严格**：`pkexec` 会清空环境变量并切到 `root`，导致与用户态 D-Bus 会话总线、`$XDG_RUNTIME_DIR` 产生 `UID`/`SO_PEERCRED` 断层；UOS 未开启开发者模式时还会拦截提权。
4. **运行环境老旧且多架构**：UOS 20（基于 Debian 10）基线为 `glibc 2.28`，麒麟 V10 SP1 多为 `glibc 2.31`；工具链精简（常缺 `kdialog`/`zenity` 或未启动 Portal）；国产/老旧集显驱动不稳定；同时覆盖 `x86_64`、`aarch64` 与存在 **ABI 1.0/2.0 不兼容**的 `loongarch64`。

---

## 二、Step 0：按你当前是否有真机选择入口

### 场景 A：已有国产真机 / 客户现场报障（先取证，再改代码）
切忌脱离目标机真实环境仅凭上游开源代码盲猜——同一系统上 X11 与 Wayland、普通用户与提权用户的行为路径完全不同。先让目标机执行取证脚本 [scripts/collect-env-info.sh](./scripts/collect-env-info.sh)（可传可选应用名参数）：

```bash
bash collect-env-info.sh my-app
```

或使用以下 10 秒内联命令抓关键指纹：

```bash
cat /etc/os-release | head -n 6
echo "SESSION=$XDG_SESSION_TYPE DESKTOP=$XDG_CURRENT_DESKTOP/$DESKTOP_SESSION DISPLAY=$DISPLAY WAYLAND=$WAYLAND_DISPLAY ARCH=$(uname -m)"
dpkg -l | grep -E 'ukui-panel|ukui-sni|ukui-kwin|kylin-wlcom|dde-dock|deepin-kwin|libdbusmenu|zenity|kdialog|xdg-desktop-portal|polkit'
RUST_BACKTRACE=1 ./my-app   # 或开启对应框架的 debug 日志前台复现，记录 EXIT_CODE=$?
```

### 场景 B：Windows 主力开发、无常驻国产真机（左移预验证）
优先阅读 [references/windows-dev-workflow.md](./references/windows-dev-workflow.md)，开局就落地三件事：
1. **防 Windows 宿主机暗坑**：`.gitattributes` 强制 Linux 脚本/`.desktop`/`DEBIAN/*` 为 LF、仅在 Linux 容器/WSL2 ext4 内打包（禁 NTFS 打包/解压）、PR 跑 `x86_64`+`aarch64` Linux 编译检查；
2. **Day-1 运行时逃生开关 + 诊断日志**：一次构建内置 `--software-render`/`--gpu-render`、`--x11`/`--wayland`、`--native-titlebar`/`--custom-titlebar`、`--debug`、`--env-check`；
3. **GitHub Actions 为主的三层预验证**：直接套用 [assets/github-actions-domestic-linux.yml](./assets/github-actions-domestic-linux.yml) 跑包体门禁（`verify-release-bundle.sh`）+ `debian:10` Xvfb 烟测（`ci-xvfb-smoke.sh`，含截图与 `kill -9` 自愈），按需辅以本地 WSL2 / openKylin & Deepin VM，把有限的真机窗口留给最后 10% 商业版专属验证。

明确入口后再按第四节路由到对应专题文档。

---

## 三、架构决策与避坑速查矩阵

| 领域 | 真坑（已验证的环境/框架事实） | 推荐最佳实践（默认首选） | 避免 / 仅兜底（不建议新项目照搬） |
| :--- | :--- | :--- | :--- |
| **提权（`pkexec`/Polkit）** | `root` 连用户态会话 D-Bus 被 `SO_PEERCRED` 拒绝；`glibc seteuid` 经 `SIGSETXID` 改全进程凭据；`pkexec` 清空环境变量；UOS 未开开发者模式返回特殊错误文案 | **权限分离**：GUI 始终以普通用户运行，仅将特权操作抽成无头 helper（`pkexec` + Polkit `.policy` 或 D-Bus 系统服务），统一分类用户取消 / 开发者模式未开 / 缺 Polkit agent | ❌ 将整个 GUI 提权重启为 `root`（迫使手写单线程 `SYS_setresuid` 拨号、自定义 DBusMenu、`chown` 与串行交接；仅维护旧项目时参阅 `privilege-and-ipc.md`） |
| **单实例 IPC** | Linux 内核对 Unix socket `connect(2)` **先查写权限、再查监听者**：残留 `root` 套接字返回 `PermissionDenied` 而非 `ConnectionRefused`，永久锁死普通用户启动 | 优先 **`flock(2)` 锁文件**或 **Linux 抽象 Unix socket（`\0<app>-<uid>`）+ `SO_PEERCRED` 校验**；若用文件型 socket，异常退出后校验 `/proc/net/unix` `inode` 自愈清理 | ❌ 只捕获 `ConnectionRefused` 而不处理 `PermissionDenied`；❌ 让 `root` 在用户 `$XDG_RUNTIME_DIR` 创建 `0755` 套接字不 `chown` |
| **显示协议与拖拽** | Wayland 禁客户端设顶层窗坐标；`winit 0.30` 移除 `WINIT_UNIX_BACKEND` 且 Wayland 无文件拖拽（`x11_window_id == 0x0`）；Slint 在 X11 调 `set_xdg_app_id` 会清空 `WM_CLASS` instance | Qt/GTK/Electron 等成熟框架**优先原生 Wayland**（避免 XWayland HiDPI 模糊）；仅在工具链确有硬限制（如 `winit 0.30` 缺 DnD）时探测 `DISPLAY` 后编程调用 `with_x11()`，并保留 `--wayland` 调试开关 | ❌ 依赖已废弃的 `WINIT_UNIX_BACKEND=x11` 环境变量；❌ 不分框架一刀切强走 XWayland |
| **任务栏与图标** | 32-bit 透明窗（`with_transparent(true)`）易被国产 WM 误判；UKUI 4.x 精确查询 `22x22`；Slint `show()` 覆盖 `_NET_WM_ICON`；Wayland 只靠 `app_id` 找 `.desktop` 且 `ukui-panel` 内存图标缓存不实时刷新 | **`.deb` 标准包**安装 `/usr/share/applications/<app_id>.desktop` + 多尺寸图标（含 `22x22`）+ `postinst` 刷缓存；窗口强制不透明 `Normal` 类型；X11 补全 `WM_HINTS` 与多尺寸 `_NET_WM_ICON` | ❌ 便携运行每次静默把 `.desktop` 指向可移动解压目录（目录移动即变坏链）；便携兜底应落盘固定 `~/.local/share/icons/hicolor/...` 且仅在缺失条目时补写 |
| **窗口标题 `<2>`** | KWin / `deepin-kwin` 见到同进程或过渡期两个同名顶层窗口时自动给新窗加 `<2>` | 托盘弹窗/辅助窗设置 `title: ""`；重开实例时确保旧窗销毁完成后再映射新窗 | ❌ 主窗与自绘弹窗共用非空标题，或新旧实例并行映射窗口 |
| **系统托盘与菜单** | `ukui-wayland` 下自绘菜单随机飘屏；`libdbusmenu-qt` 把单个 `_` 吞作助记符；`ukui-panel` 暗色主题把不透明深灰（`RGB ≈ 31,32,34` ±20）反白成白边；`IsStatusNotifierHostRegistered` 存在假阴性 | 统一使用标准 **SNI + `com.canonical.dbusmenu`（`Menu="/MenuBar"`）** 由面板原生锚定；文本 `_` 转义为 `__`；图标用透明 PNG 并避开反白灰阈值；`WontShow` 时 `assume_sni_available(true)` 重试 | ❌ 自绘 X11 弹窗菜单（需维护 `override_redirect`/防抖/`XI_RawButtonPress`/冷却等脆弱规则）+ XEmbed 兜底 |
| **文件与文件夹选择** | 精简系统常缺 `kdialog`/`zenity`/`qarma`/`yad` 且 Portal 未启动；`rfd 0.15` 传 `--no-markup` 崩溃 Zenity 3.32；GTK/Qt 无害 `stderr` 导致 `stderr.is_empty()` 把“取消”误判为失败引发连环弹窗；`aarch64` `c_char` 为 `u8` | Qt/GTK/Electron 用框架原生框（Portal 异常时设 `GTK_USE_PORTAL=0`）；非 GTK/Qt 应用走精简 4 级链：**D-Bus 校验 Portal / `kdialog` / 无 `--no-markup` `zenity` → 隔离子进程 `dlopen("libgtk-3.so.0")` → 应用内浏览器**，并用严格退出码/良性 stderr 白名单判取消 | ❌ 用 `python3` 子进程轮询 4 套 GUI 库（启动慢、环境不可控）；❌ 用耗时 `< 500ms` 猜测 Portal 不可用；❌ FFI 写死 `*const i8` 或给 GTK 变参函数传按钮 |
| **暗色标题栏与主题** | `ukui-kwin` 读 `[Colors:View] BackgroundNormal` 而非 `[Colors:Window]`；标题字与按钮 SVG 硬编码跟随全局 `org.ukui.style`（亮系统+暗应用会黑字黑底）；Slint 未绑 `no-frame` 会覆盖 `with_decorations(false)` 造成双标题栏 | 无需脱离系统主题时**优先原生 SSD**（保留圆角/阴影/贴靠）；需独立切暗色再启用 CSD（绑 `no-frame: true` 且保持 `with_transparent(false)`）。主题探测：Portal → UKUI → DDE → GNOME → KDE，优先订阅变更信号 | ❌ 不管需求默认强制全平台 CSD；❌ 仅靠 `Focused(true)` 周期性拉起外部 `dbus-send` 进程轮询 |
| **渲染策略** | 飞腾/兆芯/龙芯/景嘉微/摩尔线程等集显或开源驱动易黑屏、花屏或段错误 | 表单/工具类应用**默认 CPU 软渲染**（保留 `--gpu-render` 开关）；图形/画布/媒体类应用探测 GPU 并配合崩溃标记自动降级软渲染 | ❌ 无论应用类型一刀切禁用 GPU，或完全不留软渲染兜底路径 |
| **构建、架构与交付** | UOS 20 基线 `glibc 2.28`（Ubuntu 22.04/24.04 构建必报 `GLIBC_2.34 not found`）；LoongArch64 存在**旧世界 ABI 1.0 与新世界 ABI 2.0 二进制不兼容**；隐式 C 库（`libudev`/`libssl`/GTK）破坏跨发行版移植 | **`.deb` 首选** + 带版本号单层便携包（可选）；纯/轻 Rust 用 `cargo-zigbuild` 锁 `2.28`，含 C/C++/Qt/Electron 用 **`debian:10` / `manylinux_2_28` 容器**，无头 helper 用 `musl`；CI 必跑 [scripts/check-glibc-deps.sh](./scripts/check-glibc-deps.sh) | ❌ 盲目给 C++/Qt/Electron 项目套 `cargo-zigbuild`；❌ 未核查目标机加载器就默认分发上游 LoongArch ABI 2.0 产物 |
| **Windows 主力开发与低频实测** | Windows CRLF 破坏 `.sh`/`.desktop`/`DEBIAN/*`；NTFS 打包/解压丢 `+x`/`4755` 与软链；本地编译漏掉 Linux/`aarch64` `c_char` 差异；真机窗口稀缺难反复重编 | `.gitattributes` 强制 LF、Linux 容器/WSL2 内封包；内置运行时逃生开关（渲染/协议/标题栏/日志/`--env-check`）；走 CI `debian:10` Xvfb + WSL2 + openKylin/Deepin VM 三层预验证，真机用一次性送测四件套 | ❌ 在 Windows 上直接打 `.tar.gz`/`.deb` 或不跑 Linux 编译检查；❌ 把“改一个参数重编一轮”带到稀缺真机现场 |

---

## 四、按需查阅专题参考（渐进式加载）

仅加载当前任务相关的文件，避免无关上下文干扰：

- **Windows 主力开发、无真机三层预验证（Docker `debian:10` / WSL2 / openKylin & Deepin VM）与一次性送测包规范**：阅读 [references/windows-dev-workflow.md](./references/windows-dev-workflow.md)
- **显示协议（X11/Wayland/DnD）、任务栏与图标、`<2>` 标题、暗色标题栏与 `ukui-kwin` 主题同步**：阅读 [references/display-window-icon.md](./references/display-window-icon.md)
- **系统托盘（SNI/DBusMenu/白边/下划线）、文件与文件夹选择器、取消连环弹窗、`aarch64` `dlopen`、文件管理器定位**：阅读 [references/tray-and-dialogs.md](./references/tray-and-dialogs.md)
- **权限分离架构、`pkexec`/Polkit/UOS 开发者模式、单实例与僵尸 socket 自愈（含旧项目 `root` GUI 排雷附录）**：阅读 [references/privilege-and-ipc.md](./references/privilege-and-ipc.md)
- **渲染策略、`GLIBC <= 2.28` 工具链、LoongArch ABI、`.deb`/便携包规范、日志与崩溃观测**：阅读 [references/build-packaging-obs.md](./references/build-packaging-obs.md)

配套脚本与 CI 模板：
- 目标机只读取证：[scripts/collect-env-info.sh](./scripts/collect-env-info.sh)
- 单个构建产物 ELF / `GLIBC` / `GLIBCXX` / `NEEDED` 门禁：[scripts/check-glibc-deps.sh](./scripts/check-glibc-deps.sh)
- 整包发布预检（CRLF / 断链 / `.desktop` / `22x22` 图标 / `chrome-sandbox` / 递归全 ELF）：[scripts/verify-release-bundle.sh](./scripts/verify-release-bundle.sh)
- 无头 Xvfb + D-Bus + `kill -9` 自愈 + 截图烟测：[scripts/ci-xvfb-smoke.sh](./scripts/ci-xvfb-smoke.sh)
- GitHub Actions 工作流模板：[assets/github-actions-domestic-linux.yml](./assets/github-actions-domestic-linux.yml)

---

## 五、发布前国产系统必检清单

- [ ] **窗口与图标**：单标题栏（无双标题栏）、无 `<2>` 后缀、任务栏与标题栏图标清晰；若因工具链强走 XWayland，确认日志 `x11_window_id != 0x0`。
- [ ] **文件拖拽**：在目标会话（含 `ukui-wayland`）拖入单个/多个文件及文件夹均可正常响应。
- [ ] **系统托盘**：图标无白边、左键唤起/隐藏正常、右键菜单贴合托盘不飘屏、含 `_` 的菜单项未被吞字符、SNI 探测假阴性下仍不误退出。
- [ ] **文件/文件夹选择器**：能正常打开选择框；**点击「取消」一次立即返回且无连环弹窗**；在无 CLI 工具与无 Portal 精简机上仍可降级完成选择。
- [ ] **暗色主题与热同步**：系统亮色 + 应用暗色时标题栏背景、文字与窗口按钮清晰一致；「跟随系统」模式下切换系统深浅色可自动同步。
- [ ] **提权与异常恢复**：优先验证普通用户 GUI + Polkit helper 流程；UOS 未开开发者模式/缺代理/用户取消均有清晰中文提示；`kill -9` 强杀后普通用户可直接重开（无僵尸 socket 锁死）。
- [ ] **可观测性与脱敏**：双击闪退有启动环境指纹与 panic/致命日志落盘，日志目录遵循便携或 XDG 规范，**绝无口令/令牌明文**。
- [ ] **兼容性门禁**：`x86_64` / `aarch64` / `loongarch64`（核对 ABI 1.0/2.0）均通过 `check-glibc-deps.sh`（默认 `GLIBC <= 2.28`、`GLIBCXX <= 3.4.25`），无意外重 C 库动态依赖。
