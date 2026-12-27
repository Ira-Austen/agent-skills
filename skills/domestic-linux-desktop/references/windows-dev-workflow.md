# Windows 主力开发与低频国产真机实测工作流

当你平时只在 **Windows 10/11** 上开发、使用 **GitHub Actions** 做构建与测试、没有常驻银河麒麟或统信 UOS 物理真机（仅发版前偶尔借用客户机短时测试）时，目标是把 **80%–90%** 的国产 Linux 兼容风险左移到 **GitHub Actions 自动化门禁与无头基线容器**拦截，并保证每一次稀缺真机窗口都能凭**单次送测、单次回传**精准闭环。

## 目录

1. [Windows 宿主机跨平台暗坑（开局 Day-1 必防）](#1-windows-宿主机跨平台暗坑开局-day-1-必防)
2. [“盲飞交付”的 Day-1 防御性设计](#2-盲飞交付的-day-1-防御性设计)
3. [三层预验证体系（GitHub Actions 为主 + 本地可选加速）](#3-三层预验证体系github-actions-为主--本地可选加速)
4. [稀缺真机窗口：一次性送测包规范](#4-稀缺真机窗口一次性送测包规范)

---

## 1. Windows 宿主机跨平台暗坑（开局 Day-1 必防）

在 Windows 上写代码、跑本地测试时，有四类低级故障**在 Windows 下完全无感，一上 Linux 就直接闪退或编译失败**：

### 1.1 CRLF（`\r\n`）破坏 Linux 文本资产
- `*.sh`、`run.sh`、`.desktop`、`.policy`、`DEBIAN/control`、`DEBIAN/postinst`、`DEBIAN/postrm` 若在 Windows 编辑器/Git `autocrlf` 下保存为 CRLF，放到 Linux 执行时会直接报：
  ```text
  /usr/bin/env: 'bash\r': No such file or directory
  ```
  双击桌面图标时没有终端承接 stderr，表现就是“无声闪退”。
- **根治措施**：项目根目录第一时间提交 `.gitattributes` 强制 LF，并在 CI 中校验零 `\r` 字节：
  ```gitattributes
  *.sh        text eol=lf
  *.desktop   text eol=lf
  *.policy    text eol=lf
  *.service   text eol=lf
  DEBIAN/*    text eol=lf
  ```

### 1.2 NTFS 打包 / 解压丢失权限与破坏软链接
- **红线**：严禁在 Windows NTFS 上打包或中转解压 Linux `.tar.gz` / `.deb`。NTFS 会丢失可执行位 `+x`、丢失 Electron `chrome-sandbox` 的 `root:root 4755` SUID 位，还会把 `.so` 软链接破坏成普通文本或断链。
- **正确做法**：所有 Linux 发行包（`.deb` 与便携 `.tar.gz`）**必须在 Linux CI、Docker 容器或 WSL2 ext4 文件系统内构建与封包**（不要放在 `/mnt/c/...` 上打包）。

### 1.3 大小写敏感与路径分隔符
- Windows NTFS 大小写不敏感，而 Linux ext4 严格区分大小写（例如 `MyApp.png` vs `myapp.png`、`.desktop` 的 `Icon=` / `StartupWMClass=` 与实际文件名不一致）。
- 所有跨平台代码统一使用 `/` 或语言标准路径拼接（如 `PathBuf::join` / `path.join`），不要硬编码 `\\`。

### 1.4 条件编译腐烂与跨架构类型差异
- 在 Windows 上执行 `cargo check` / 本地编译**不会编译** `#[cfg(target_os = "linux")]` 分支，也抓不到 `aarch64` 下 `c_char` 为 `u8`（`x86_64` 为 `i8`）导致的 FFI 编译错误。
- **正确做法**：每次 PR 都在 CI（或本地 WSL2 / Docker / `cargo-zigbuild`）中至少对 `x86_64-unknown-linux-gnu` 与 `aarch64-unknown-linux-gnu` 做完整 Linux 编译检查；遇到 `dlopen` 等 C FFI 一律使用 `std::ffi::c_char` 且避免向变参函数传动态参数。

---

## 2. “盲飞交付”的 Day-1 防御性设计

在没有真机反复调试的情况下，**把“改代码 → 重编 → 找机器”的 5 轮排障压成“现场加参数试一圈”的 1 轮**：

### 2.1 必配运行时逃生开关（一次构建现场测多组假设）
在第一天就把下列命令行开关（及对应环境变量）埋入启动入口，并在 `--help` 中列清：

| 维度 | 推荐开关 | 现场用途 |
| :--- | :--- | :--- |
| **渲染后端** | `--software-render` / `--gpu-render` | 排查国产显卡驱动黑屏、花屏、段错误 |
| **显示协议** | `--x11` / `--wayland` | 对照验证 XWayland 拖拽、HiDPI 模糊与 Wayland 弹窗定位 |
| **标题栏模式** | `--native-titlebar` / `--custom-titlebar` | 在 `ukui-kwin` 亮/暗色异常时一键切换对照 |
| **日志级别** | `--debug` / `--log-level=debug` | 无需重编即抓取全量协议、后端选择与弹窗耗时信息 |
| **文件对话框**（非 GTK/Qt 框架） | `--dialog-backend=<portal\|kdialog\|zenity\|gtk3\|builtin>` | 快速定位目标机哪一级选择器缺失或卡死 |

### 2.2 Day-1 诊断与自检能力
- **启动环境指纹日志**：程序启动首行落盘版本、构建架构、`DISPLAY`/`WAYLAND_DISPLAY`/`XDG_SESSION_TYPE`/`XDG_CURRENT_DESKTOP`、最终显示后端与底层窗口句柄（如 `x11_window_id=0x...`）、渲染后端及图标/日志路径。
- **致命错误落盘**：注册全局 panic / 未捕获异常 / 致命信号钩子，覆盖写入 `<app>-last-error.log`，杜绝双击闪退变“黑盒”。
- **可选 `--env-check` 自检模式**：无需弹窗即输出当前环境检测结论、各回退项可用性与最终选择的后端策略。
- **设置页导出入口**：提供「打开日志目录」和「一键导出脱敏诊断包」（**严禁包含明文口令/私钥/Token**）。

### 2.3 保守稳健的默认值
在无法高频真机验证时，默认策略应偏向“宁可朴素但绝对稳”：
- 工具/表单类应用**默认纯 CPU 软渲染**；
- 尽量零/最小编译期 C 动态库（锁死 `GLIBC <= 2.28`、`GLIBCXX <= 3.4.25`）；
- 系统托盘统一走标准 **SNI + `com.canonical.dbusmenu`**（避开 Wayland 飘屏）；
- 涉及特权操作一律**权限分离**（普通用户 GUI + 无头 `pkexec` helper + Polkit `.policy`）；
- 非 GTK/Qt 应用务必自带**应用内文件浏览器兜底**，确保极端精简系统下核心流程可用。

---

## 3. 三层预验证体系（GitHub Actions 为主 + 本地可选加速）

按你的日常模式，**Layer 1 与 Layer 2 全部交给 GitHub Actions 自动跑**（直接复用模板 [assets/github-actions-domestic-linux.yml](../assets/github-actions-domestic-linux.yml)）；本地 WSL2 / Docker / 开源 VM 仅作为想提前可视化自测时的**可选加速层**。

### Layer 1：GitHub Actions 构建期静态与包体门禁
- 构建完成后立即在 Linux job 内封包（`.deb` 或 `.tar.gz`），再解包执行 [scripts/verify-release-bundle.sh](../scripts/verify-release-bundle.sh)：
  ```bash
  bash verify-release-bundle.sh unpacked 2.28 3.4.25
  ```
- 一键拦截：文本文件 CRLF、断链软链、`.desktop` 语法与缺失 `StartupWMClass`/`Icon=`、相对路径 `Icon=`、`hicolor` 缺少 `22x22` 图标、Electron `chrome-sandbox` 权限提醒，以及**全目录所有 ELF**（主程序、`.so*`、`.node`、插件）调用 [scripts/check-glibc-deps.sh](../scripts/check-glibc-deps.sh) 校验 `GLIBC <= 2.28` 与 `GLIBCXX <= 3.4.25`。

### Layer 2：GitHub Actions `debian:10`（`glibc 2.28`）无头容器烟测
- 在极简 **`debian:10`（buster）** job 容器（刻意不装 `zenity`/`kdialog`、不启 Portal、无 GPU）内执行：
  1. **安装生命周期**：`dpkg -i` → `--help`/`--env-check` → `dpkg -r` → `dpkg -P`；
  2. **无头运行 + 强杀自愈 + 窗口/截图取证**：直接调用 [scripts/ci-xvfb-smoke.sh](../scripts/ci-xvfb-smoke.sh)，在 `xvfb-run` + `dbus-run-session` + `openbox` 下验证启动存活 5 秒、采集 `xprop`（`WM_CLASS` / `WM_HINTS` / `_NET_WM_ICON`）/ `xwininfo`、截 `smoke.png`，再 **`kill -9` 强杀并重启**验证单实例无僵尸 socket 锁死；
  3. **Artifact 回传**：无论成败（`if: always()`）上传 `smoke.png`、`x11-window-inspect.txt` 与 `smoke-*.log`，你在 Windows 浏览器里直接看渲染结果和日志。

### GitHub Actions 必避 4 个专项坑

1. **`ubuntu-latest` 已是 Ubuntu 24.04（`glibc 2.39`）**：严禁把宿主机 runner 直接编出的动态链接产物发布给 UOS 20 / 麒麟 V10 SP1（必报 `GLIBC_2.34 not found`）。纯 Rust 用 `cargo-zigbuild` 锁 `.2.28`，含 C/C++/Qt/Electron 用 `manylinux_2_28` 或 `debian:10` 容器。
2. **`debian:10`（buster）已归档 EOL**：在 GitHub Actions 中直接 `apt-get update` 会 404 或校验过期。需先将源切换到 `archive.debian.org` 并加 `-o Acquire::Check-Valid-Until=false`（模板已内置）；或改用源仍活跃的 `quay.io/pypa/manylinux_2_28_*`（AlmaLinux 8，`glibc 2.28`）。
3. **`actions/upload-artifact` 跨 job 传散装文件会丢权限与软链**：**必须**在 Linux job 内先打包成 `.deb` 或 `.tar.gz` 再上传，严禁直接把解开的可执行文件/库目录丢给下一个 job（会丢 `+x`、`4755` SUID 与 `.so` 软链）。
4. **GitHub Actions 上跑 `aarch64` 验证的选型**：
   - 编译检查（Rust）：优先 `cargo-zigbuild --target aarch64-unknown-linux-gnu.2.28`（最快，免费 x86_64 runner 即可）；
   - `aarch64` 容器烟测：优先原生 ARM64 runner（如 `runs-on: ubuntu-24.04-arm` + `container: debian:10`）；备选在 x86_64 runner 上用 `docker/setup-qemu-action@v3` + `--platform linux/arm64`（速度慢，但能提前抓 `aarch64` `dlopen`/FFI 崩溃）。

### Layer 3（按需可选）：Windows 本地可视化验证（WSL2 WSLg + 免费开源 VM）
1. **WSL2 + WSLg**（Win10/11 开箱即用）：同时暴露 `WAYLAND_DISPLAY` 和 XWayland `DISPLAY`，适合日常快速验证协议切换、`winit 0.30` `with_x11()` 文件拖拽、CSD 缩放与双击最大化、`dlopen("libgtk-3.so.0")`、软渲染外观。
2. **本地虚拟机装免费开源社区版**（Hyper-V / VMware / VirtualBox）：
   - **openKylin（开放麒麟）**：真实的 `ukui-panel` / `ukui-kwin` / `peony`，覆盖 `.desktop`/面板缓存、暗色标题栏、SNI 反白白边、`_` 吞字符、文件框连环弹窗等约 90% 的麒麟专属坑。
   - **Deepin 社区版**：真实的 `dde-dock` / `deepin-kwin` / `dde-file-manager`，复现 UOS DDE 托盘、`<2>` 去重与 X11 主题行为。

### 清晰认知：仍必须留给商业真机的“最后 10%”
以下行为在 WSL2 与开源社区 VM 中**无法 100% 等价模拟**，借到真机时请把宝贵时间优先花在这几项上：
- **统信 UOS 20 商业版非开发者模式**下的 `pkexec` / 签名 / 权限拦截提示文案；
- **银河麒麟 V10 SP1 商业版 `kysec`** 安全加固与三权分立策略拦截；
- **特定国产显卡实机驱动**（景嘉微 / 摩尔线程 / 飞腾集显 / 兆芯集显）的渲染与休眠唤醒表现；
- **真实 `loongarch64` 旧世界（ABI 1.0）硬件**上的动态链接器（`/lib64/ld.so.1`）与指令集兼容性。

---

## 4. 稀缺真机窗口：一次性送测包规范

每次只借到半小时真机测试时，切忌空手拿一个裸二进制去点点看。统一准备以下**送测四件套**：

1. **带版本号的安装包与（可选）便携测试包**：内置第 2 节全部运行时逃生开关（`--software-render`/`--gpu-render`、`--x11`/`--wayland`、`--native-titlebar`/`--custom-titlebar`、`--debug`、`--env-check`）。
2. **只读取证脚本**：随包附带 [scripts/collect-env-info.sh](../scripts/collect-env-info.sh)。
3. **5 分钟极简验收单（按优先级排序）**：
   - 装包与启动：双标题栏/默认齿轮/`<2>` 后缀检查、无声闪退复现；
   - 核心交互：拖入文件、添加文件（**重点验证点一次取消不连环弹窗**）、托盘左键唤起与右键菜单不飘屏/无白边/`_` 未被吞；
   - 亮暗切换：亮系统 + 应用切暗色后标题栏文字与按钮可读；
   - 提权与强杀：普通用户 GUI + Polkit helper 流程（特别记录 UOS 非开发者模式文案），`kill -9` 后可直接重开；
   - 逃生开关对照：仅在异常项上加 `--x11` / `--wayland` / `--software-render` / `--native-titlebar` 各测一次并记录现象。
4. **一条命令打包回传取证**：
   ```bash
   OUT="/tmp/<app>-field-report"
   mkdir -p "$OUT"
   bash collect-env-info.sh <app> > "$OUT/env-report.txt" 2>&1
   cp -a "${XDG_STATE_HOME:-$HOME/.local/state}/<app>/"*.log ./<app>*.log "$OUT/" 2>/dev/null || true
   ./<app> --debug --env-check > "$OUT/env-check.txt" 2>&1 || true
   tar -czf "${OUT}.tar.gz" -C /tmp "<app>-field-report"
   echo "回传文件: ${OUT}.tar.gz"
   ```
   凭这一个压缩包 + 几张异常截图，即可在 Windows 开发机上一次性精准定位根因，不再浪费下一次真机机会。
