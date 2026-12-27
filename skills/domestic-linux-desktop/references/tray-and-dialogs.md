# 系统托盘、文件选择器与文件管理器定位

## 目录

1. [系统托盘与右键菜单](#1-系统托盘与右键菜单)
2. [文件与文件夹选择器（含取消连环弹窗与 `aarch64` `dlopen`）](#2-文件与文件夹选择器含取消连环弹窗与-aarch64-dlopen)
3. [在文件管理器中定位导出文件](#3-在文件管理器中定位导出文件)

---

## 1. 系统托盘与右键菜单

### 默认推荐方案：标准 SNI + `com.canonical.dbusmenu`
无论使用 `QSystemTrayIcon`、Electron `Tray`、`libayatana-appindicator3` 还是 Rust `ksni`，都应**统一走标准 `StatusNotifierItem`（SNI）+ `com.canonical.dbusmenu`（`Menu="/MenuBar"`）**，由 `ukui-panel` / `dde-dock` 原生渲染菜单并自动锚定到托盘图标位置。

### 四个真实深坑

1. **`ukui-wayland` 下自绘托盘菜单「随机飘屏」**
   - 若声明 `Menu="/NO_DBUSMENU"` 并处理 `ContextMenu(x, y)` 自绘菜单窗，在 `ukui-wayland` 下由于 Wayland 严禁客户端设置顶层窗屏幕坐标，合成器会把菜单摆放到随机位置。
   - 正确做法：导出标准 `Menu="/MenuBar"`，实现 `com.canonical.dbusmenu`（`GetLayout`、`GetGroupProperties`、`GetProperty`、`Event`、`EventGroup`、`AboutToShow` 及 `LayoutUpdated` 信号），交给面板内置 `libdbusmenu-qt5` 原生渲染。

2. **`libdbusmenu-qt` 吞掉单个下划线 `_`**
   - `libdbusmenu-qt` 会把菜单文本中的单个 `_` 解析为快捷键助记符并吃掉（例如 `USB_DISK` 变成 `USBDISK`，`backup_v1.pdf` 变成 `backupv1.pdf`）。
   - 正确做法：所有下发给 DBusMenu 的动态标签统一将 `_` 转义为 `__`。

3. **`ukui-panel` 暗色主题把深灰图标反白出「一圈白边」**
   - `ukui-panel`（`statusnotifierbutton.cpp`）在深色主题下对 `IconPixmap` 执行 `getBlackThemeIcon()`：**凡是不透明像素且满足 `|R-31|<20 && |G-32|<20 && |B-34|<20` 的深灰像素，都会被强制反白为纯白 `(255, 255, 255)`**。
   - 若图标带有接近 `#1e242b`（`RGB(30, 36, 43)`）的不透明深灰圆角底板或外框，在深色任务栏上会变成刺眼的白色方框。
   - 正确做法：
     - 首选：走原生 SNI + 带透明通道的 PNG/SVG 图标或图标主题名（避免误触发不透明底色反白）；
     - 兜底：若必须提供不透明垫底色，使用彩色或明显远离 `RGB(31±20, 32±20, 34±20)` 的色值（如深蓝 `#1e3a8a`，`B=138`）。

4. **SNI 宿主探测假阴性**
   - 部分 UOS / 麒麟环境中 `StatusNotifierWatcher` 实际可用，但 `IsStatusNotifierHostRegistered` 返回 `false`。
   - 正确做法：在 `ksni` 返回 `Error::WontShow` 时，使用 `assume_sni_available(true)` 自动重试一次，避免误判“无托盘”导致用户点击关闭窗口后进程直接退出。

> [!WARNING]
> **仅历史参考（不推荐新项目使用）**：若因极其特殊的原因必须在纯 X11 下维护自绘托盘弹窗，必须同时满足 5 条脆弱规则，缺一不可：① `override_redirect(true)` + `WindowType::PopupMenu`；② 映射并往返同步后再 `ConfigureWindow(StackMode::ABOVE)` 与 `SetInputFocus`；③ ~300ms 焦点防抖忽略面板回抢导致的瞬闪消失；④ 用 XInput2 `XI_RawButtonPress` 监听外部点击，**严禁 `XGrabPointer`**（易锁死桌面或吞事件）；⑤ ~300ms / 48px 同坐标冷却防止点击托盘图标收起时释放事件重弹。**现代项目请一律改用标准 DBusMenu。**

---

## 2. 文件与文件夹选择器（含取消连环弹窗与 `aarch64` `dlopen`）

### 框架优先原则
- **Qt / GTK / Electron**：直接使用框架自带的文件对话框；若目标机 `xdg-desktop-portal` 异常（卡顿、无响应、样式崩坏），可通过 `GTK_USE_PORTAL=0` 强制直走原生 GTK3/Qt 对话框。
- 下列回退链主要面向**不内置原生文件框的跨平台/纯渲染 GUI（如 Rust + Slint / egui / iced）**。

### 国产精简机上的三个真坑

1. **外部 CLI 工具与 Portal 同时缺失**
   - 精简安装的麒麟 / UOS 常未预装 `kdialog` / `zenity` / `qarma` / `yad`，且未运行或未正确配置 `xdg-desktop-portal`（导致调用瞬间空返回）。
2. **`rfd 0.15` + 老版 Zenity 3.32 参数不兼容**
   - `rfd 0.15` 的 Zenity 回退会传 `--no-markup`，而在麒麟/UOS 常见的 **Zenity 3.32** 上该参数不被识别，直接报错退出。
3. **无害 `stderr` 警告把「取消」误判成「工具不可用」，引发连环弹窗**
   - 在麒麟 / UKUI 上，GTK3 与 Qt5 对话框哪怕完全正常，也会向 `stderr` 输出大量无害警告：`Gtk-WARNING`、`Gtk-Message`、`dbind-WARNING`、`Failed to load module`、`QSocketNotifier`、`Fontconfig`、`libpng warning`。
   - 若判定逻辑写了 `exit == 1 && stderr.is_empty()` 才算用户取消，用户点一次「取消」就会被误判成故障，逐级继续弹出下一个选择器。

### 推荐精简 4 级回退链（剔除脆弱反模式）

> [!IMPORTANT]
> **不要**把 `python3` 轮询 `PyQt5/PySide2/gi.Gtk/tkinter` 塞进生产回退链（启动慢、Python 环境不可控、易触发额外依赖崩溃），也**不要**用 `elapsed < 500ms` 猜测 Portal 是否可用（用户手快点取消也可能 `< 500ms`）。

所有选择器调用必须放在**后台线程**执行，并加 `dialog_busy` 防连点锁：

1. **D-Bus 明确探测 `xdg-desktop-portal`（或 UKUI/DDE 下优先 `kdialog`）**
   - 通过 D-Bus 查询 `org.freedesktop.portal.Desktop` 是否在 `NameHasOwner` 或 `ListActivatableNames` 中；**只有 D-Bus 错误或后端不可用**才降级，Portal 返回 `Response::Cancel` 直接视为用户取消并终止回退。
2. **外部 CLI：`kdialog` / `zenity` / `qarma` / `yad`**
   - 启动前先**清理应用私有的 `LD_LIBRARY_PATH` / `LD_PRELOAD`**（防止便携包自带库污染系统 `zenity` / `kdialog` 导致启动即崩）。
   - 调用 `zenity` 时**显式省略 `--no-markup`**，兼容 Zenity 3.32。
3. **隔离子进程 `dlopen("libgtk-3.so.0")`**
   - 以自身可执行文件带内部参数（如 `--internal-gtk-dialog`）启动短命子进程，设置 `GTK_USE_PORTAL=0` 并运行时 `dlopen("libgtk-3.so.0")`。
   - **好处**：无需用户安装任何 CLI 工具，且主二进制保持**零编译期 GTK/GLib 动态链接依赖**，GTK 的崩溃/线程/全局状态也被完全隔离在子进程内。
   - **严格退出码契约**：约定 `0 = 已选择`、`1 = 用户取消`、`2 = 不可用`。
4. **内置应用内文件/文件夹浏览器弹窗**
   - 提供主目录/桌面/下载/文档快捷跳转、上级目录、过滤与多选，确保极端精简环境下点击按钮**永远有响应**。

### 杜绝「取消后连环弹窗」的判定规则

- **自带严格退出码契约的助手（如 `--internal-gtk-dialog`）**：`exit == 1` **一律**返回 `Cancelled` 并立即终止回退，完全忽略 `stderr` 警告。
- **外部 CLI（`kdialog` / `zenity` / `qarma` / `yad`）**：当 `exit == 1` 时，只要满足以下任一条件即视为 `Cancelled`：
  - `stderr` 为空；
  - `is_benign_gui_stderr(&stderr)` 为真（所有非空行均匹配已知无害前缀：`Gtk-WARNING`、`Gtk-Message`、`dbind-WARNING`、`Failed to load module`、`QSocketNotifier`、`Fontconfig`、`libpng` 等）；
  - 耗时 `>= 250ms`。
  - 仅在瞬间（`< 250ms`）且含真实错误（如未知参数、无法连接显示）退出时，才视为 `Unavailable` 继续回退。

### `aarch64` 运行时 `dlopen("libgtk-3.so.0")` 两条 FFI 铁律

1. **严禁写死 `*const i8`**
   - 在 `aarch64-unknown-linux-gnu` 上 `c_char` 是 **`u8`**，而在 `x86_64-unknown-linux-gnu` 上是 **`i8`**。所有 C 字符串签名必须统一使用 `std::ffi::c_char` 与 `CString` / `CStr`。
2. **严禁向 `gtk_file_chooser_dialog_new` 传可变参数按钮列表**
   - System V AMD64 与 AAPCS64 对可变参数函数的寄存器传参规则不同。函数指针签名保留 C-variadic 以保证 ABI 一致，但调用时**只传 4 个固定参数 + `ptr::null()` 立即结束变参列表**，随后改用非变参的 `gtk_dialog_add_button` 添加「取消」（`-6`）与「打开/选择」（`-3`）按钮。

---

## 3. 在文件管理器中定位导出文件

按以下顺序回退，避免仅打开父目录丢失文件高亮：
1. D-Bus 标准接口 `org.freedesktop.FileManager1.ShowItems`（传递 `file://` URI）；
2. UOS：`dde-file-manager --show-item <path>`；
3. 银河麒麟：`peony --show-items <path>`；
4. 通用兜底：`xdg-open <parent_dir>`。
