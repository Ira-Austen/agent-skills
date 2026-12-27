# 显示协议、窗口图标与暗色标题栏

## 目录

1. [X11 vs Wayland / XWayland 与文件拖拽](#1-x11-vs-wayland--xwayland-与文件拖拽)
2. [任务栏条目与窗口图标（X11 & Wayland）](#2-任务栏条目与窗口图标x11--wayland)
3. [窗口标题 `<2>` 后缀去重坑（KWin / `deepin-kwin`）](#3-窗口标题-2-后缀去重坑kwin--deepin-kwin)
4. [暗色标题栏、`ukui-kwin` 私有逻辑与主题热同步](#4-暗色标题栏ukui-kwin-私有逻辑与主题热同步)

---

## 1. X11 vs Wayland / XWayland 与文件拖拽

### 环境分裂现状
- **统信 UOS 20（DDE / `deepin-kwin`）**与旧版银河麒麟多运行在 **X11**。
- **银河麒麟 V10 SP1（UKUI 3.x / `ukui-kwin-wayland`）**默认运行在 **Wayland（`ukui-wayland`）**，同时通常提供 XWayland（`DISPLAY=:0`）。

### 按框架分流（避免一刀切强切 XWayland）

| 框架 / 技术栈 | 默认协议建议 | 原因与权衡 |
| :--- | :--- | :--- |
| **Qt 5/6、GTK 3/4、Electron、Tauri** | **优先原生 Wayland**（保留 X11 回退开关） | Wayland 原生支持清晰 HiDPI 缩放、手势与拖拽；仅在遇到特定厂商 Wayland 合成器 Bug 时按需回退 XWayland |
| **Rust + `winit 0.30` / Slint** | 需文件拖拽或依赖 `x11_window_id` 时**编程强制 X11（XWayland）** | `winit 0.30` 尚未实现 Wayland 下的 `WindowEvent::DroppedFile` / `HoveredFile`，且 Wayland 下无法设顶层窗坐标 |

> [!NOTE]
> 强制走 XWayland 的代价：在 `ukui-wayland` 高分屏（125%/150%/200%）分数缩放下可能出现轻微模糊或缩放不一致，且失去原生 Wayland 触摸板手势。因此应**保留 `--wayland` 参数**方便对照验证与未来框架升级后切回原生。

### Rust / `winit 0.30` 专项真坑
1. **`WINIT_UNIX_BACKEND` 已在 `winit 0.30` 中被移除**
   - 在 `winit-0.30.x/src/platform_impl/linux/mod.rs` 中，后端选择只检查 `attributes.forced_backend`。只要 `WAYLAND_DISPLAY` 非空且未显式强制，即便设置了 `WINIT_UNIX_BACKEND=x11`，底层仍会走 Wayland，日志表现为：
     ```text
     XDG_SESSION_TYPE=wayland DISPLAY=:0 WAYLAND_DISPLAY=wayland-0 WINIT_UNIX_BACKEND=x11
     [window] underlying x11_window_id=0x0
     ```
   - 正确做法：先用纯 Rust `x11rb::connect(None)` 探测 `DISPLAY` 是否真正可连接（防止 XWayland 异常时直接崩溃），再用 `EventLoop::<SlintEvent>::with_user_event()` 构造 builder 并调用 `EventLoopBuilderExtX11::with_x11()`，传入 `BackendSelector::new().with_winit_event_loop_builder(ev_builder)`；保留 `--wayland` 逃生阀。
2. **X11 下不要调用 `slint::set_xdg_app_id(...)`**
   - Slint 在 X11 下调用 `set_xdg_app_id` 会清空 `WM_CLASS` 的 instance 字段，破坏桌面任务栏/图标分组匹配。
   - **仅在真正走 Wayland 时**调用 `slint::set_xdg_app_id("<app_id>")`；X11 下保持 `WM_CLASS = ("<app_id>", "<app_id>")`。

---

## 2. 任务栏条目与窗口图标（X11 & Wayland）

### 常见现象与根因

| 现象 | 真实根因 |
| :--- | :--- |
| 任务栏完全看不到窗口，或切后台后图标消失 | 1. 窗口启用了 32-bit 透明（`with_transparent(true)`），部分国产 WM/面板误判为特效窗；<br>2. 缺少 ICCCM `WM_HINTS`（`input=true` / `NormalState` / `window_group`）与 `WM_CLIENT_LEADER`；<br>3. 窗口隐藏到托盘再 `show()` 时残留 `_NET_WM_STATE_SKIP_TASKBAR` / `SKIP_PAGER`。 |
| X11 下任务栏显示默认齿轮图标 | 1. 图标框架（如 Slint）在 `show()` 时会覆写 `_NET_WM_ICON` 为单尺寸；<br>2. **UKUI 4.x 会精确查询 `22x22` 尺寸**，缺少该档位即回落默认图标。 |
| Wayland 下任务栏显示默认齿轮图标 | Wayland 协议**不传输窗口像素图标**，`ukui-kwin-wayland` / `ukui-panel` 完全靠 `app_id` 查找 `.desktop` 的 `Icon=`；便携包无 `.desktop` 文件必丢图标。 |
| 刚装好或写入 `Icon=<app_id>` 仍不显示 | 运行中的 `ukui-panel` 内存中 `QIcon::fromTheme` 图标主题缓存**不会实时刷新**，重启面板前可能仍找不到新图标。 |

### 推荐最佳实践

1. **`.deb` 标准包（首选）**
   - 安装 `/usr/share/applications/<app_id>.desktop`（含 `StartupWMClass=<app_id>`、`Icon=<app_id>`）与多尺寸图标 `/usr/share/icons/hicolor/{16x16,22x22,24x24,32x32,48x48,64x64,128x128,scalable}/apps/<app_id>.{png,svg}`。
   - 在 `postinst` / `postrm` 中执行 `update-desktop-database` 与 `gtk-update-icon-cache -f -t /usr/share/icons/hicolor`。
2. **窗口创建属性（跨栈通用）**
   - 强制非透明主窗口（`winit`/Slint：`.with_transparent(false)`）并声明普通窗口类型（`WindowType::Normal`）。
   - 同时设置 X11 与 Wayland 窗口类名为一致的 `<app_id>`。
3. **X11 完整 ICCCM / EWMH 与多尺寸 `_NET_WM_ICON`**
   - 写入 `WM_HINTS`（`input=true`、`NormalState`、`window_group`）、`WM_CLIENT_LEADER`、`_GTK_APPLICATION_ID`、`_KDE_NET_WM_DESKTOP_FILE`（有 `.desktop` 时优先绝对路径）。
   - 向根窗口发 ClientMessage 移除残留的 `_NET_WM_STATE_SKIP_TASKBAR` / `_NET_WM_STATE_SKIP_PAGER`。
   - `_NET_WM_ICON` 提供非预乘 ARGB32 七档尺寸：**`[16, 22, 24, 32, 48, 64, 128]`**（务必包含 `22x22`）。
   - 若使用 Slint/会覆写属性的工具包：在首次拿到 `x11_window_id`（映射前）写全量属性并 `conn.sync()`；在 `ui.show()` 之后、前 2 次 `RedrawRequested` 与 `Focused(true)` 时再次补写 `_NET_WM_ICON`。
4. **便携模式兜底（受限场景，切忌污染已安装环境）**
   - 若系统与用户目录均**不存在** `<app_id>.desktop`，才按需创建 `~/.local/share/applications/<app_id>.desktop`（设 `StartupWMClass=<app_id>`、`NoDisplay=true`，若已有旧条目则保留其 `Exec=` 且不加 `NoDisplay=true`）。
   - **不要**把 `Icon=` 指向临时或可移动的解压目录（用户移动/删除目录会留下失效 `.desktop`）。应将 PNG 落盘到固定路径 `~/.local/share/icons/hicolor/128x128/apps/<app_id>.png`（同步放 `64x64`），并将 `Icon=` 指向该**固定绝对 PNG 路径**：Qt5 `QIcon::fromTheme(absPath)` 与 `XdgDesktopFile::icon()` 遇绝对路径会直接读盘，**绕过运行中 `ukui-panel` 未刷新的主题缓存**。

---

## 3. 窗口标题 `<2>` 后缀去重坑（KWin / `deepin-kwin`）

- **现象**：在 UOS（`deepin-kwin`）或 KWin 下窗口标题变为 `MyApp <2>`。
- **根因**：KWin 看到同一应用同时存在两个同名顶层窗口时自动编号去重。常见诱因：
  1. 自绘弹窗/托盘菜单/悬浮窗与主窗口共用同一个非空标题；
  2. 重启或提权接管时，新窗口已经映射，旧窗口尚未收到销毁完成（`DestroyNotify`）。
- **解法**：
  - 辅助窗口、弹窗、托盘菜单显式设置空标题（如 Slint `title: ""`）。
  - 单实例重启/接管改为串行交接：旧实例先 `hide()` + X11 往返同步 + 退出事件循环并销毁原生窗口后再确认退出，新实例留出极短缓冲（如 30ms）给 WM 处理 `DestroyNotify` 后再映射主窗。

---

## 4. 暗色标题栏、`ukui-kwin` 私有逻辑与主题热同步

### 三层已核实根因（`ukui-kwin` & Slint）

1. **为什么只写 `[Colors:Window]` / `[WM]` 标题栏还是纯白？**
   - 核查 `ukui-kwin` 源码（`plugins/kdecorations/ukui/ukui-decoration.cpp` 与 `decorationpalette.cpp`）：`UKUI::Decoration::paint` 绘制标题栏背景读取的是 `QPalette::Base`——即 KWin `.colors` 文件里的 **`[Colors:View] BackgroundNormal`**，而不是 `[Colors:Window]` 或 `[WM]`。缺失 `[Colors:View]` 直接回落 `#FFFFFF`。
2. **为什么补齐 `[Colors:View]` 仍出现“黑字黑底”？**
   - `ukui-decoration.cpp` 与 `button.cpp` 把标题文字颜色（`m_fontActiveColor`）与最小化/最大化/关闭按钮 SVG **硬编码跟随全局 `org.ukui.style`（`m_themeId`）**。因此当系统处于亮色（`ukui-default`）而应用独自切换暗色时，只改背景色必然导致黑字黑图标盖在黑底上。
3. **为什么设置了 `with_decorations(false)` 反而出现“双标题栏”？**
   - Slint（`i-slint-backend-winit`）在 `update_window_properties` 中会无条件调用：
     ```rust
     winit_window_or_none.set_decorations(!window_item.no_frame());
     ```
   - 若仅在 winit hook 里设 `with_decorations(false)` 而未在 Slint 根窗口绑定 `no-frame: true`，Slint 会把装饰框重新改回 `true`，出现系统标题栏与自绘标题栏叠在一起的双标题栏。

### SSD vs CSD 选型原则

| 场景 | 推荐方案 | 理由 |
| :--- | :--- | :--- |
| 应用仅“跟随系统”深浅色 | **原生标题栏（SSD）** | 保留系统原生圆角、阴影、最大化贴靠与标题栏右键菜单；为 KDE/UKUI `.colors` 补全 `[Colors:View]` |
| 应用必须在亮色系统上支持**独立暗色模式** | **一体式自绘标题栏（CSD）** | 唯一能避免 `ukui-kwin` 黑字黑底的方案；同时保留 `--native-titlebar` / `--custom-titlebar` 调试开关 |

### CSD 实现要点（尤其是 Slint / `winit`）
- 根窗口绑定 `no-frame: root.use-custom-titlebar;`，同时在 Linux winit hook 中**保留 `.with_transparent(false)`**（防止 `no_frame` 默认启用透明窗口影响任务栏显示）。
- **拖动与双击最大化不冲突**：不要在 `pointer-event` 的 `down` 阶段立刻调用 `drag_window()`，而是在 `moved` 且位移 `>= 3px` 时触发一次。
- **8 向缩放手柄**：非最大化态下在四边（`4–5px`）与四角（`10×10px`）放置透明热区调用 `drag_resize_window(ResizeDirection::...)`；顶部手柄仅 `4px` 高，避免遮挡右上角窗口按钮。
- 监听 `Resized` 事件同步 `is_maximized` 状态，确保快捷键/系统贴靠后图标切换正确。

### 5 级系统深浅色探测与热同步
按可靠性与通用性排序：
1. **Freedesktop Portal**：`org.freedesktop.portal.Settings` `Read("org.freedesktop.appearance", "color-scheme")`（`1` = dark、`2` = light）。
2. **UKUI**：`org.ukui.style` 的 `style-name`（如 `ukui-dark` / `ukui-black` vs `ukui-default` / `ukui-light`）。
3. **UOS / Deepin**：`com.deepin.daemon.Appearance` 的 `GtkTheme`（如 `deepin-dark`）。
4. **GNOME**：`org.gnome.desktop.interface` 的 `color-scheme` 与 `gtk-theme`。
5. **KDE / 环境变量兜底**：`~/.config/kdeglobals` 中的 `ColorScheme=`，以及 `GTK_THEME`。

**热同步方式**：
- 应用内已有 D-Bus / GSettings 客户端时，**优先订阅属性/设置变更信号**（如 `SettingChanged`、`Changed`、`PropertiesChanged`），即时响应零开销。
- 仅在无长驻 D-Bus 连接的轻量工具中，退化为「跟随系统」模式下于 `Focused(true)` 触发异步非阻塞探测（带防重入标志），避免频繁 `spawn` 外部 `dbus-send` 进程。
