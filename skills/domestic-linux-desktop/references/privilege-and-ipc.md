# 提权（`pkexec`/Polkit）与单实例 IPC 避坑

## 目录

1. [推荐架构：权限分离（GUI 永不跑 `root`）](#1-推荐架构权限分离gui-永不跑-root)
2. [`pkexec` / Polkit / UOS 开发者模式常见坑](#2-pkexec--polkit--uos-开发者模式常见坑)
3. [单实例 IPC 与僵尸 Socket 锁死坑](#3-单实例-ipc-与僵尸-socket-锁死坑)
4. [历史遗留附录：维护既有 `root` GUI 应用时的排雷手册](#4-历史遗留附录维护既有-root-gui-应用时的排雷手册)

---

## 1. 推荐架构：权限分离（GUI 永不跑 `root`）

在国产桌面（尤其是 `ukui-wayland` 与 UOS）上把**整个 GUI 进程重启为 `root`**会同时触发五类系统级冲突：Wayland 会话隔离、用户态会话 D-Bus `SO_PEERCRED` 拒绝、托盘/菜单退化、`$XDG_RUNTIME_DIR` 产生 `root` 属主僵尸 socket/配置、新旧窗口并存导致标题 `<2>`。

新项目与重构项目应**始终保持 GUI 以普通用户运行**，采用以下任一权限分离模式：

- **模式 A：按需无头 helper（推荐，适合低频特权操作，如磁盘修复/挂载/卸载/系统配置）**
  - 随 `.deb` 安装独立的无头 CLI helper（如 `/usr/lib/<app>/<app>-helper`）与 Polkit 策略文件 `/usr/share/polkit-1/actions/<reverse.domain>.policy`（设置 `auth_admin_keep` 并提供简体中文 `<message xml:lang="zh_CN">`）。
  - GUI 通过 `pkexec /usr/lib/<app>/<app>-helper <subcmd>` 拉起，双方用 **stdin/stdout JSON-lines** 通信（严禁把敏感信息放进命令行参数，避免 `ps` 泄露）。
  - 仅 helper 内运行特权代码，界面、图标、托盘、文件对话框、配置与日志完全留在用户态。

- **模式 B：常驻特权后端（适合高频监控/实时事件）**
  - D-Bus **系统总线**服务 + `org.freedesktop.PolicyKit1.Authority` 按调用鉴权；或由普通用户 GUI 一次拉起单个无头 `root` helper 子进程，通过匿名管道/`socketpair` 交互。

---

## 2. `pkexec` / Polkit / UOS 开发者模式常见坑

1. **错误分类与可操作中文指引**
   不要向用户直接甩出原始退出码或英文 stderr。集中分类处理 `pkexec` 退出码与输出：
   - **退出码 `126`**：用户主动取消或关闭了授权弹窗 → 静默返回或温和提示“已取消授权”。
   - **UOS 未开启开发者模式**：UOS 在未开启开发者模式时会拦截提权并返回特定错误文案（**并非**标准取消码）→ 识别关键词并提示前往「控制中心 → 通用 → 开发者模式」开启。
   - **缺少 Polkit 认证代理**：无 `polkit-ukui-authentication-agent-1` / `dde-polkit-agent` / `polkit-gnome-authentication-agent-1` 运行时，提权会直接报找不到 agent → 提示当前会话缺少认证代理或引导通过终端执行诊断。
   - **退出码 `127`**：策略缺失、路径不可执行或权限配置错误 → 记录 stderr 并提示安装完整性问题。

2. **`pkexec` 会清空环境变量**
   - `pkexec` 默认剥离几乎所有用户态环境变量（包括 `DISPLAY`、`XAUTHORITY`、`WAYLAND_DISPLAY`、`XDG_RUNTIME_DIR`、`DBUS_SESSION_BUS_ADDRESS`、`LANG` 等）。
   - 对于无头 helper，**不要依赖继承的环境变量**，所需参数一律通过显式 CLI 参数或 stdin JSON 传入，并在 helper 内固定安全 `PATH` 与 `LC_ALL=C.UTF-8`（若需解析系统命令输出）。

---

## 3. 单实例 IPC 与僵尸 Socket 锁死坑

### 内核级真坑：`PermissionDenied` 优先于 `ConnectionRefused`
如果一个 `root` 进程曾在 `/run/user/1000/` 下创建了 `<app>.sock`（属主 `root:root`、权限 `0755`），即便该进程已经崩溃退出，普通用户再调用 `UnixStream::connect()` 时，Linux 内核会**先校验文件写权限、再校验是否存在监听进程**。因此返回的是 **`PermissionDenied`** 而非 `ConnectionRefused`。

如果单实例代码只把 `ConnectionRefused` 视为陈旧 socket 清理，普通用户从此**再也打不开软件**，除非手动 `sudo rm`。

### 推荐预防方案（按首选顺序）
1. **`flock(2)` 锁文件**（纯单实例防多开，不需要唤醒已有窗口时最简单可靠）。
2. **Linux 抽象 Unix socket（`\0<app>-<uid>`）+ `SO_PEERCRED` 校验 UID**
   - 不在文件系统留下任何文件，即使进程被 `kill -9`，**内核也会自动回收**，永无僵尸文件或属主权限问题。
3. **文件型 Unix socket（需要跨权限或非 Linux 兼容时）**
   - 统一放在 `$XDG_RUNTIME_DIR/<app>.sock`，权限 `0600`。
   - **自愈逻辑**：遇到 `ConnectionRefused` 时直接 `remove_file` 后重试绑定；遇到 `PermissionDenied` 且**父目录属于当前用户**（可安全 unlink）时，读取 socket 的 `inode` 并核查 `/proc/net/unix`，确认没有任何存活监听者后再 `remove_file` 重试。

---

## 4. 历史遗留附录：维护既有 `root` GUI 应用时的排雷手册

> [!CAUTION]
> **仅限无法短期完成权限分离重构的旧项目维护使用**。新项目请直接采用第一节的权限分离架构，不要主动引入以下复杂性。

### 4.1 `pkexec env` 必须显式透传的上下文
若旧项目仍需提权重启 GUI，通过 `pkexec env ...` 显式透传：
- 图形与会话：`DISPLAY`、`XAUTHORITY`（缺失时兜底 `$HOME/.Xauthority`）、`WAYLAND_DISPLAY`、`XDG_RUNTIME_DIR`、`XDG_SESSION_TYPE`、`XDG_CURRENT_DESKTOP`、`XDG_SESSION_DESKTOP`、`DESKTOP_SESSION`、`DBUS_SESSION_BUS_ADDRESS`、`LANG`、`LC_ALL`（及必要的渲染开关如 `SLINT_BACKEND=winit-software`）；
- 应用上下文：原桌面用户 `UID`（同时兜底读 `PKEXEC_UID` / `SUDO_UID` / `$XDG_RUNTIME_DIR` 属主 UID）、固定图标主题目录路径与 `.desktop` 绝对路径。

### 4.2 `root` 线程安全连接用户态会话 D-Bus（`SO_PEERCRED` 断层）
- **问题**：`EUID = 0` 连接 `/run/user/1000/bus` 时，用户态 `dbus-daemon` 校验 `SO_PEERCRED.uid == 1000` 并比对 SASL `AUTH EXTERNAL`，直接拒绝 `UID = 0`，导致原生 SNI/DBusMenu 失败。
- **两个致命误区**：
  - ❌ **禁止调用 `libc::seteuid(session_uid)`**：glibc 的 `seteuid` 会通过 `SIGSETXID` 信号广播修改**全进程所有线程**的凭据，与后台 `root` 线程产生严重权限竞争。
  - ❌ **禁止在切了 EUID 的线程里直接调用 `zbus::Builder::session()`**：`zbus` 内部会把 `connect_addr` 抛到全局 `spawn_blocking` 线程池（该线程 `EUID` 仍为 `0`）；且其内部执行器线程若从非 root 线程派生会继承降权凭据。
- **唯一安全拨号方式（Rust/`zbus`）**：
  1. 启动一个**一次性短命拨号线程**；
  2. 在该线程内直接调用 Linux 原生系统调用 **`libc::syscall(libc::SYS_setresuid, -1, session_uid, -1)`**（Linux 内核中 `SYS_setresuid` **严格只修改当前线程 `struct cred`**）；
  3. 在同一线程内直接调用 `UnixStream::connect_addr` 连接会话总线 socket（保证 `SO_PEERCRED.uid == session_uid`）；
  4. 将该流交给 `zbus::connection::Builder::async_io_unix_stream(stream).user_id(session_uid).internal_executor(false)` 完成握手与总线名/对象注册；
  5. 拨号线程立即退出，回到 `root` 线程后驱动 `conn.executor()`，确保进程内所有常驻线程全程保持 `root`。

### 4.3 `root` 写出的 socket、配置与日志属主
- `root` 绑定 socket 后、原子 `rename` 正式名之前，立即 `chown` 回父目录原桌面用户并设权限 `0600`（`root` 凭 `CAP_DAC_OVERRIDE` 仍可访问，普通用户也能正常唤醒提权窗口，异常退出后返回正常的 `ConnectionRefused`）。
- 提权状态下写入配置文件或崩溃日志后，立即 `chown` 回目录原用户并设 `0644`。
- 提权新实例在 `show()` 之前原子接管 socket 并向旧实例发 `QUIT`，旧实例 `hide()` + 同步销毁原生窗口并退出后才放行新实例映射窗口（留约 30ms 给 WM 处理 `DestroyNotify`），防止出现 `<2>` 标题。
