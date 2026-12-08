# Sunshot · Windows 截图工具（Flutter + Rust）

一款常驻系统托盘的 Windows 截图软件。界面由 Flutter 编写，所有 Windows 原生能力（抓屏、窗口枚举、剪贴板位图、托盘、全局热键、置顶悬浮窗、窗口样式控制）由 Rust `cdylib` 通过**纯 C ABI + `dart:ffi`** 提供，不依赖 `flutter_rust_bridge` 之类的代码生成器，也没有任何第三方窗口/托盘插件。

---

## 功能

| 能力 | 说明 |
| --- | --- |
| 区域截图 | 先冻结整个虚拟桌面，再拖动自由框选；**选区确认后，在选区内按住左键拖动即可整体移动选择框**（尺寸不变、自动限制在虚拟桌面内，移动后复制 / 标注 / 置顶都按新位置取图）；操作栏贴在选区**下方靠右**并跟随移动；支持多显示器、负坐标副屏；鼠标移动时跟随**像素放大镜**（最近邻放大、像素网格、十字准星、坐标 / RGB / HEX / 选区尺寸），可在设置里关闭 |
| 窗口截图 | 基于 `DwmGetWindowAttribute(DWMWA_EXTENDED_FRAME_BOUNDS)` 枚举可见窗口，鼠标悬停自动高亮并点击选中 |
| 全屏截图 | 一次捕获整个虚拟桌面 |
| 复制到剪贴板 | **保留原始物理像素**，一次写入 `CF_DIB` / `CF_DIBV5` / `CF_BITMAP` 与注册格式 `PNG` / `image/png`，并声明实际 DPI，粘贴到微信 / Word / 浏览器不糊 |
| 复制画质设置 | 启动面板提供「剪贴板保留原始分辨率」开关（默认开）；遇到忽略 DPI 信息、把图片显示得过大的旧应用可一键切回「按屏幕尺寸复制」 |
| 自动复制到剪贴板 | 设置里可开启：**选区一确认就自动写入剪贴板**，不用再按 `Enter` / 点「复制」；浮层故意保留，仍可继续标注 / 置顶 / 保存。标注完成后会把带标注的结果再自动复制一次。默认关闭 |
| 复制后自动关闭 | 点工具条「复制」或按 `Enter` / `C` 成功写入剪贴板后，截图浮层（含就地标注）立即关闭并回到托盘，用托盘气泡给出反馈；可在设置里关闭（默认开）。**自动复制不触发关闭**，两个开关互不干扰 |
| 启动时最小化 | 默认启动后不弹主窗口、只在托盘常驻；托盘左键 / 右键「显示主界面」随时打开。可在设置里关闭（默认开） |
| **开机自动启动** | 主界面「常规设置」一键开关（默认关）：写入当前用户 `HKCU\...\Run\Sunshot`，值为**当前 exe 的绝对路径**，无需管理员权限，任务管理器「启动应用」可见；关闭开关即移除。便携版移动目录后启动一次会自动刷新路径，注册表写入失败时开关保持不变并提示 |
| **便携下载包** | `tools\make_portable.py` 产出免安装 zip / 7z（单个 `Sunshot\` 目录 + 中文说明 + SHA256 校验）。包内 `portable.txt` 让配置写在程序目录而非 `%APPDATA%`，整个文件夹搬走不残留、删除即卸载 |
| 自定义全局快捷键 | 主界面「自定义快捷键」区域点一下按钮再按下组合键即可录制，立即生效并保存到本机；托盘菜单的快捷键提示同步更新。每项可单独清除，也可一键恢复默认。**`PrintScreen` 组合（如 `Ctrl + Print Screen`）**因 Windows 不向应用发送该键的「按下」消息，改由录制框里的修饰键勾选 + 组合按钮设置，同时也支持「按住修饰键、再松开 PrtSc」的按键捕获 |
| 桌面置顶图片 | Rust 创建 `WS_EX_LAYERED \| WS_EX_TOPMOST \| WS_EX_TOOLWINDOW` 独立悬浮窗，浮在桌面所有普通窗口之上；带**浅蓝色双层边框**（只画在显示缓冲上，复制 / 保存仍是原图像素）；整块图片任意位置按住即可自由拖动（含跨显示器 / 负坐标副屏），滚轮缩放、右键菜单（复制 / 保存 / 切换置顶 / 关闭） |
| 就地标注 | **不打开新窗口、不切换页面**：编辑器直接叠在冻结画面的当前选区上，工具条贴在选区**下方靠右**（选区贴近底部时自动翻到上方，仍保持右对齐）；文字、矩形线框、直线、箭头、画笔、**马赛克**；颜色 / 粗细 / 撤销重做 / 移动 / 删除；**文字工具可独立设置字体（Segoe UI / 微软雅黑 / 黑体 / Consolas / Times New Roman / Arial / Verdana / Georgia / Courier New / Impact）、字号（12–64px）、粗体、斜体和文字颜色**，每段文字都记住自己的样式，输入前实时预览；标注工具条的**「完成」按钮直接复制标注后的图片**（行为与原「复制」一致，原复制按钮已移除；复制后是否关闭浮层仍由「复制后自动关闭」开关决定），`Esc` 把标注烧录进选区并返回工具栏，之后复制 / 置顶 / 保存都带标注 |
| **马赛克** | 标注工具条新增「马赛克」（`M` 一键切换），拖动即可打码；用 **8 / 16 / 28 物理像素**三档**块平均色**真实像素化，不是半透明遮盖或取单像素，导出 PNG / 剪贴板 / 置顶图里都是被抹平的像素。进入编辑器时预生成三张降采样位图，拖动时**实时预览**，每个标注只记录矩形与档位（一次 `drawImageRect`，全屏打码也不卡）；矩形向外对齐整格，避免边缘漏出半格敏感内容。源图未就绪时**失败即遮蔽**（不透明色块），不会露出原图 |
| 保存 PNG | 点「保存」或按 `S` 弹出 Windows 原生「另存为」对话框，可选目录、改名、覆盖确认；默认文件名 `Sunshot_yyyyMMdd_HHmmss.png`，首次打开在 `%USERPROFILE%\Pictures\Sunshot`。**上次保存目录写入 `settings.json`，下次（含重启后）直接定位到该目录**；取消不写文件。截图保存、标注里保存、置顶图片右键保存都走同一个对话框。对话框打开期间会**临时隐藏并降级全屏截图浮层**、关闭后原样恢复，因此不会被冻结画面遮住 |
| DPI 缩放适配 | 200% 缩放下框选 400×300（逻辑像素）：**保存的 PNG** 仍是 400×300，不会变成 800×600；**剪贴板**保留 800×600 全分辨率并标注 192 DPI；置顶悬浮窗保持物理像素 1:1 覆盖选区且画面清晰 |
| **实时** DPI / 分辨率适配 | 原生隐藏顶层窗口监听 `WM_DISPLAYCHANGE` / `WM_DPICHANGED` / `WM_DEVICECHANGE` / `WM_SETTINGCHANGE`，Dart 每秒轮询显示器矩形 + 每屏有效 DPI 指纹。**改缩放、改分辨率、插拔显示器都无需重启**：自动刷新虚拟桌面尺寸、导出缩放比与缓存的主窗口几何；正在截图时会用新尺寸重新冻结画面。主界面「外观与显示」实时展示分辨率 / 缩放 / DPI |
| 浅色 / 深色主题 | 可**跟随 Windows**（读 `AppsUseLightTheme`，切换即时生效）或手动锁定浅色 / 深色；**主界面、截图浮层工具条、模式切换、就地标注编辑器、文字输入框、放大镜读数、toast 与选区标签**共用一套主题化调色板，原生沉浸式标题栏同步切换，设置立即保存。浮层面板用高不透明度的浅/深表面保证盖在暗化截图上仍清晰；标注**画笔颜色**（含白 / 黑）不随主题改变 |
| 单实例启动 | 命名 mutex 保证只运行一个进程；再次启动会立即退出并激活已有实例的主界面、弹出托盘提示，**不会出现第二个托盘图标**，也不会重复注册热键 / 创建第二个 Flutter engine |
| 托盘常驻 | 托盘图标 + 右键菜单；关闭主窗口只隐藏不退出 |

### 快捷键

**默认组合**（三个都可以在主界面里改）：

| 热键 | 动作 |
| --- | --- |
| `Ctrl + Shift + A` / `PrintScreen` | 区域截图 |
| `Ctrl + Shift + W` | 窗口截图 |
| `Ctrl + Shift + S` | 全屏截图 |
| `Esc` | 取消截图；**标注中＝完成标注并返回选区工具栏**（第二次才关闭浮层）；关闭当前置顶图片（焦点在该图片上时） |
| `Enter` / `C` / `Ctrl+C` | 选区确认后复制（并遵循「复制后自动关闭」）；在已确认选区内**双击**同样复制 |
| `A` / `P` / `S` / `R` | 选区确认后：标注 / 置顶 / 保存 PNG / 重新框选 |
| `Ctrl+Z` / `Ctrl+Y` / `Del` | 标注中：撤销 / 重做 / 删除选中标注 |
| `M` | 标注中：切换到马赛克工具（文字输入框内按下时由输入框接管，不会切工具） |

`C` / `A` / `P` / `S` / `R` 只是**截图浮层内的单键快捷方式**（与工具栏按钮共用同一个 Dart 回调），不是全局热键：仅在选区已确认、未处于标注 / 文字输入、且没有按住 `Ctrl / Alt / Shift / Win` 时生效。`Ctrl+C` 是例外：按 `Ctrl` 且无其它修饰键时同样调用复制；在已确认选区内双击也走同一复制回调。`M` 同理，但只在**标注中且未打开文字输入框**时生效。

录制规则：点击某一项的热键按钮 → 按住至少一个 `Ctrl / Alt / Shift / Win` 再点主键 → 立即生效；支持 `A–Z`、`0–9`、`F1–F12`、方向键、常用标点等；单独按 `Esc` 取消录制，`「清除」` 禁用该项。两个动作不能抢同一个组合，`Win + L` / `Win + Print Screen` 等系统保留组合会被拦下；若组合已被其它程序占用，Rust 注册失败会通过事件队列在主界面提示。

**`PrintScreen` 的特殊处理**：Windows 把 `VK_SNAPSHOT` 实现为系统预定义热键（`IDHOT_SNAPDESKTOP` / `IDHOT_SNAPWINDOW`），**只向普通窗口发送 `WM_KEYUP`，没有 `WM_KEYDOWN`**，所以基于按键按下的录制框永远收不到它 —— 这就是「不能把 `Ctrl + PrintScreen` 录成快捷键」的根因。录制框因此提供两种方式：① 下半部分勾选 `Ctrl / Alt / Shift / Win` 后点「使用 … + Print Screen」按钮（默认已勾 `Ctrl`，一步即可得到 `Ctrl + Print Screen`）；② 直接按住修饰键再按下并松开 `Print Screen`，录制框在该键的 `KeyUpEvent` 到达时用 `HardwareKeyboard` 的修饰键状态还原组合。`RegisterHotKey(MOD_CONTROL, VK_SNAPSHOT)` 等带修饰键的组合在 Windows 11 上均可成功注册（实测），且与默认的裸 `PrintScreen` 可以并存；单独 `Win + Print Screen` 由系统保留，设置阶段直接拒绝。`PrintScreen → 区域截图` 仍是独立开关（默认开），被 Windows「截图工具」占用时会提示、不影响其它热键。

其它固定交互：托盘左键 = 显示主界面；托盘右键 = 菜单（三种截图 / 显示主界面 / 关闭全部置顶 / 退出）。

设置保存在 `%APPDATA%\Sunshot\settings.json`（纯 Dart 写 JSON，无 `shared_preferences` 等插件）：`copyClosesWindow`、`startMinimized`、`clipboardFullResolution`、`printScreenHotkey`、`magnifier`、`autoCopyToClipboard`、`launchAtStartup`、`themeMode`（`system` / `light` / `dark`）与 3 条 `hotkeys`。文件损坏、缺失或来自旧版本（缺少新字段）会按字段回退到默认值，不会阻止启动。**便携包例外**：exe 同目录存在 `portable.txt` 时改写到 `<程序目录>\settings.json`，主界面「常规设置」底部会显示当前配置文件路径；删掉该标记即恢复 `%APPDATA%` 行为。

---

## 架构

```
┌──────────────────────── Flutter (Dart) ─────────────────────────┐
│ main.dart → app.dart（状态机：home / selecting）                  │
│   home.dart        启动面板、常规设置、外观与显示、快捷键录制 UI     │
│   settings.dart    纯 Dart：设置模型 + JSON 持久化（含便携模式）    │
│   app_theme.dart   浅/深 ThemeData + 浮层 OverlayColors 调色板       │
│   ui_policy.dart   纯 Dart：主题解析、浮层 ARGB 调色板、显示快照、   │
│                    导出缩放比、DPI 变化决策（可直接单测）           │
│   hotkeys.dart     纯 Dart：MOD/VK 模型、键码映射、冲突检测         │
│   hotkey_recorder.dart  组合键录制对话框                           │
│   selection.dart   冻结画面 + 选区 painter + 工具条 + 单键快捷键    │
│   editor.dart      InlineEditor：叠在选区上的就地标注               │
│   magnifier.dart   跟随光标的像素放大镜（IgnorePointer，不吃点击）   │
│   loupe_math.dart  纯 Dart：取色 / 边缘裁剪 / 放大映射 / HEX        │
│   mosaic.dart      纯 Dart：块平均色降采样 + 网格对齐（可单测）     │
│   annotations.dart 标注数据模型 + 绘制（含马赛克）                 │
│   shot_actions.dart 裁切 / 合成 / 编码 / 复制 / 置顶 / 保存        │
│   png_dpi.dart     纯 Dart：给 PNG 注入 pHYs DPI 元数据            │
│   native.dart      dart:ffi 绑定（含热重注册 / 托盘气泡）           │
└───────────────────────────┬─────────────────────────────────────┘
                            │ 纯 C ABI（sunshot_native.dll）
┌───────────────────────────▼─────────────────────────────────────┐
│ Rust / native (crate-type = cdylib, windows-sys 0.48)             │
│   capture.rs    BitBlt(CAPTUREBLT) → RGBA8888；窗口枚举；显示器指纹│
│   clipboard.rs  CF_DIB / CF_DIBV5 / CF_BITMAP + PNG，带 DPI 元数据 │
│   windowctl.rs  Flutter HWND：无边框 / 全屏虚拟屏 / 置顶 / 隐藏；  │
│                 DPI 变化时重算缓存窗口矩形                         │
│   system.rs     Windows 主题读取 + 沉浸式标题栏 + 隐藏系统监听窗    │
│   autostart.rs  HKCU\...\Run 开机自启注册 / 查询 / 移除            │
│   hotkeys.rs    运行时热键快照，tray 线程反注册 / 重注册            │
│   tray.rs       托盘图标、动态菜单、全局热键、原生消息循环          │
│   pinwin.rs     UpdateLayeredWindow 置顶图片窗（命令队列跨线程）    │
│   lib.rs        事件队列 + 26 个 #[no_mangle] 导出                  │
└───────────────────────────┬─────────────────────────────────────┘
                            │
┌───────────────────────────▼─────────────────────────────────────┐
│ C++ runner（flutter create 生成的 windows/runner）                 │
│   main.cpp      单实例 mutex + 标题设为 "Sunshot"                  │
│   win32_window.cpp  拦截 WM_CLOSE → 隐藏到托盘；overlay 期间跳过    │
│                     WM_DPICHANGED 的建议矩形（避免缩小冻结浮层）   │
│   CMakeLists    ALL target 每次构建同步 Rust DLL + install 规则      │
└─────────────────────────────────────────────────────────────────┘
```

**关键设计**

- **冻结屏幕而非透明穿透**：截图前先隐藏自己的窗口，Rust 抓取整块虚拟桌面，Flutter 用一张不透明全屏窗口显示「冻结帧」，在其上做遮罩与框选。避免 DWM 透明 / 鼠标穿透 / 分层窗口的兼容性地狱，且天然支持多屏不同 DPI（所有坐标用物理像素，UI 端按 `画布尺寸 / 图像尺寸` 换算）。
- **抓屏与显示全程保留物理像素**：runner manifest 声明 `PerMonitorV2`，Rust 的 `GetSystemMetrics` / `BitBlt` 工作在**物理像素**，而 Flutter 选区浮层按**逻辑像素**布局。`sunshot_screen_info()` 用 `GetDeviceCaps(LOGPIXELSX)` 报告 `dpr`；Dart 以 `PlatformDispatcher.devicePixelRatio` 为初值、再由 `SelectionScreen` 用实际「画布宽 / 虚拟屏物理宽」校正，得到 `ShotActions.outputScale = 1/dpr`。冻结画面、标注画布、置顶悬浮窗始终保留完整物理像素，屏幕显示 1:1 且清晰。实测 3840×2160 @200%：置顶窗口物理 734×550 正好 1:1 覆盖对应选区。
- **「文件尺寸」与「剪贴板画质」分开处理**：**保存的 PNG**（以及置顶图右键「保存为 PNG」用的缓存 PNG）在导出边界经 `_outputImage()` 高质量缩到逻辑尺寸，满足「图片 size 保持住」——全屏保存为 1920×1080，区域截图为 367×275，选区角标显示的也是这个尺寸。**剪贴板不再降采样**：早期版本把复制也走这条缩放链路，200% 屏上等于先把小字抹掉一半再交给接收方放大，粘贴后画质严重下降。现在工具栏复制、编辑器复制与置顶图右键「复制」都直接送出原始物理像素。
- **剪贴板一次写入五种格式 + DPI 元数据**（`clipboard.rs::copy_image`）：
  1. `CF_DIB`（40 字节头，32bpp `BI_RGB`，bottom-up BGRA）与 `CF_DIBV5`（124 字节头，显式 `LCS_sRGB` 色彩空间），两者的 `biXPelsPerMeter` / `biYPelsPerMeter` 都写成 `96 * dpr / 0.0254`（200% → 7559 px/m = 192 DPI），让读取 DPI 的应用按选区的物理大小显示，而不是把高分辨率图放大到 2 倍。
  2. 注册格式 `PNG` 与 `image/png`：Dart 把 `ui.Image.toByteData(png)` 的无损字节交给 `png_dpi.dart` 注入 `pHYs` 块（同样的 DPI），再原样放进剪贴板。Chrome / 微信 / 企业微信 / QQ 等优先取这个格式，像素零损失。
  3. `CF_BITMAP`：由同一份 DIB 字节 `CreateDIBitmap` 生成，保留给只认 DDB 的老应用。
  所有格式在**一次** `OpenClipboard` / `EmptyClipboard` 事务里写入（分两次调用会互相清空），每个 HGLOBAL 独立分配，避免系统接管后重复释放。32bpp `BI_RGB` 的第 4 字节是保留位而非 alpha，强制写 255，避免部分应用把整张图当透明。
- **两条复制路径共享一个开关**：`sunshot_set_clipboard_full_resolution()` 写入 Rust 全局标志，Dart 工具栏复制与原生置顶窗右键菜单同时遵守。默认开启＝全分辨率＋DPI 元数据；关闭＝缩到逻辑尺寸并按 96 DPI 标注，用于完全忽略 DPI 信息、粘贴后图片偏大的旧应用。旧 DLL 缺少新导出时 `NativeApi.init()` 会降级到 `sunshot_copy_rgba`，不会因符号查找失败而崩溃。
- **单一原生消息循环**：托盘窗口、全局热键、所有置顶图片窗口都由同一个后台线程创建并泵消息。Dart 通过 `sunshot_pin_rgba` 把创建请求放进命令队列，由该线程的 50ms 定时器取出执行（否则窗口会因创建线程没有消息循环而失去响应）。
- **置顶窗口是真正独立的桌面窗口**：`UpdateLayeredWindow` 只负责绘制表面，必须再 `ShowWindow` 才会出现；窗口过程处理 `WM_NCHITTEST` 直接返回 `HTCLIENT`，绕开分层窗口按 alpha 逐像素命中测试的规则，因此透明像素也能作为拖拽把手。建窗时**无条件** `ShowWindow(SW_SHOWNOACTIVATE)`（置顶发生在屏幕冻结之后，新窗口不可能被拍进那张截图；条件显示曾被 `CAPTURE_HIDDEN` 的队列时序坑成不可见窗口）。拖动用 `SetCapture` + `SetWindowPos(SWP_NOZORDER)` 保持置顶层级。
- **四重保险，强制排在所有窗口之上**：
  1. 建窗带 `WS_EX_TOPMOST`，`assert_topmost()` 写回样式位并 `SetWindowPos(HWND_TOPMOST)` 推到 topmost 带**最顶端**；`ShowWindow` 之后再声明一次。
  2. `WM_WINDOWPOSCHANGED` 事件驱动自愈：发现 `hwndInsertAfter != HWND_TOPMOST` 且未带 `SWP_NOZORDER`，立即重新声明（自身的提升传 `-1`，不会递归）。
  3. 后台定时器每 **100ms** 兜底重新声明；不再因 `DRAG` 状态卡住而永久停摆。
  4. Dart 在隐藏浮层 / 主窗口后同步调用 `sunshot_raise_pins()`，并在 320ms 后再调一次 —— 隐藏全屏浮层会改变前台窗口，Windows 恰在此时重排 Z 序。
  同时 **隐藏主窗口时会撤销它的 `WS_EX_TOPMOST`**（`hide_and_demote`）：一个隐藏但仍属 topmost 组的全屏窗口会在重排时被重新插到图片之上。实测置顶图片稳定排在 Z 序 topmost 组前列；强行 `SetWindowPos(HWND_BOTTOM)` 压到最底后立刻检查，`WindowFromPoint` 仍命中图片。
- **窗口定位按进程隔离**：`util.rs::flutter_hwnd()` 遍历同类同名窗口、用 `GetWindowThreadProcessId` 只接受本进程的 HWND，杜绝多实例互相操控主窗口。
- **截图时不把自己拍进去**：进入截图流程先 `sunshot_set_pins_visible(0)` 隐藏全部置顶图片，冻结屏幕后退出浮层再恢复。
- **退出浮层不还原默认窗口**：`sunshot_overlay_mode(0, ...)` 只做 `ShowWindow(SW_HIDE)` + 撤销 topmost 样式位，恢复带标题栏的原始样式推迟到 `sunshot_show_normal()` / `sunshot_activate()`。因此点击「置顶」后桌面上只会出现图片，不会闪出默认主窗口。
- **事件轮询代替 FFI 回调**：Rust 把托盘 / 热键事件压进 `Mutex<VecDeque<String>>`，Dart 每 60ms 调 `sunshot_poll_event()` 取 JSON。
- **运行时热键重注册必须在托盘线程完成**：`RegisterHotKey(NULL, ...)` 把热键绑定到**调用线程**的消息队列，所以 `sunshot_set_hotkeys()` 只更新 `hotkeys.rs` 里的快照并 `PostMessageW(tray_hwnd, WM_APP+2)`，由托盘窗口过程执行 `UnregisterHotKey(1..4)` → `RegisterHotKey(...)`。额外统一带上 `MOD_NOREPEAT`，避免长按重复触发截图。注册失败（组合被别的软件占用）会压一条 `hotkey_failed` 事件，Dart 在主界面提示；托盘菜单文字由同一份标签生成，永远不会和实际热键不一致。若 Dart 比托盘线程先启动，快照会在托盘窗口创建后自动应用一次。
- **「复制后关闭」与反馈**：`SelectionScreen` / `InlineEditor` 的 `_copy()` 成功后调用 `onCopyDone` → `_afterCopy()`：退出 overlay、恢复置顶图片、隐藏主窗口、同步抬升置顶层级。因为此时已经没有可见窗口承载 Flutter toast，改由 `sunshot_notify()` 弹托盘气泡。`Enter` / `C` 与工具条按钮共用同一条 `_copy()` 路径。开关关闭时保留原行为（浮层停留 + 窗口内 toast）。
- **「最小化启动」是隐藏到托盘而不是任务栏**：C++ runner 在**首帧之后**才 `ShowWindow`，因此 Dart 在 `initState`、首帧回调、350ms 定时各隐藏一次，并用 `_startupGuard` 保证托盘打开主界面后不会被延迟隐藏误关；900ms 后守卫自动失效。关闭该开关时启动即 `show_normal()`。若 DLL 加载失败则保持窗口可见，避免程序彻底不可见。
- **设置零插件持久化 + 便携模式**：`settings.dart` 直接把 JSON 写到 `%APPDATA%\Sunshot\settings.json`；`hotkeys.dart` 是纯 Dart（不 import Flutter），模型 / 键码映射 / 冲突检测因此可以在普通 Dart VM 上跑回归脚本。旧 DLL 缺少 `sunshot_set_hotkeys` / `sunshot_notify` 时 FFI 绑定降级为 no-op，启动不会崩。便携模式只看 exe 同目录有没有 `portable.txt`：有则配置写到程序目录，没有则沿用 `%APPDATA%`。标记**只存在于打包脚本生成的压缩包里**，开发目录不带它，所以端到端脚本用临时 `APPDATA` 注入设置的行为不受影响。
- **开机自启是可回写的 HKCU 项，而不是安装包副作用**：`autostart.rs` 通过 `RegOpenKeyExW` / `RegSetValueExW(REG_SZ)` / `RegDeleteValueW` 维护 `HKCU\Software\Microsoft\Windows\CurrentVersion\Run\Sunshot`。命令由 Dart 传入的 `Platform.resolvedExecutable` 生成（`canonicalize` 后去掉 `\\?\` 前缀、加引号），**不读宿主进程路径**——验证脚本用 Python 加载同一个 DLL 时才能指定真实的 `sunshot.exe`。每次启动由 `_syncAutostart()` 重新应用已保存的开关，因此便携包换目录、或注册表项被外部改坏，都会自动修正；写入失败（组策略禁止）时开关保持原值并弹提示，不会显示一个假的「已开启」。全新配置（还没有 settings.json 的第二份拷贝）启动时**不动**注册表，避免误删另一份安装的自启项。关闭开关是幂等的，删除不存在的项也返回成功。
- **右键菜单与置顶自愈不能同时抢 Z 序**：`TrackPopupMenu` 会创建一个独立的 topmost `#32768` 菜单窗口并排在 owner 之上；而 100ms watchdog / `WM_WINDOWPOSCHANGED` 自愈一旦在菜单打开期间执行 `SetWindowPos(HWND_TOPMOST)`，不透明的置顶图片就会重新盖住菜单，表现为「右键菜单弹不出来」。`pinwin.rs` 用 `MENU_OPEN: AtomicBool` 在菜单打开期间同时暂停 watchdog **和**事件自愈，并先 `ReleaseCapture()`、设置前台窗口，用 `TPM_RETURNCMD | TPM_NONOTIFY` 与 `WM_NULL` 收尾。
- **浅蓝边框只画在显示缓冲上**：`draw_border()` 在 `pin.shown`（resample 后的显示缓冲）外圈写深蓝描边、内圈写浅蓝，不碰 `pin.rgba`。因此右键「复制」「保存为 PNG」拿到的仍是原始像素，边框纯粹是视觉提示。实测外圈 `(59,130,196)`、内圈 `(154,213,255)`、中心白色。
- **单实例在 C++ runner 最早期拦截**：`CreateMutexW(L"Local\\Sunshot.SingleInstance.v1")` 若得到 `ERROR_ALREADY_EXISTS`，就向已有进程的 `SunshotTrayWindow` 投递 `WM_APP+3` 并立即 `EXIT_SUCCESS` —— 发生在创建 Flutter engine / 托盘 / 热键**之前**。Rust 托盘窗口过程收到 `SECOND_INSTANCE_MESSAGE` 后 `show_normal()`、压一条 `show` 事件并弹气泡。互斥句柄刻意保持到进程结束，不提前 `CloseHandle`。
- **就地标注不再切换页面**：`app.dart` 状态机从 `home / selecting / editing` 收窄为 `home / selecting`，独立的 `EditorScreen` 被重写为 `InlineEditor`，由 `SelectionScreen` 用 `Positioned.fill` 叠在**同一个冻结浮层**上，再以 `Positioned.fromRect` 把 `RawImage` + `AnnotationPainter` + 手势精确对到选区矩形。浮层 chrome 只有 `SelectionScreen` 的一个 `Focus`，Esc / Del / Ctrl+Z / Ctrl+Y 通过 `GlobalKey<InlineEditorState>` 转发；**唯一的例外是文字标注输入框**：`EditableText.autofocus` 用的是 `FocusScope.autofocus`，在祖先 Focus 已占焦点时是空操作，文本框会永远拿不到键盘、Backspace 被外层当成「删除选中标注」吞掉。因此 `_startText()` 在下一帧显式 `requestFocus()` 给独立的 `_textFocus`，`SelectionScreen` 在 `isTextEditing` 时把 Backspace / Delete / Ctrl+Z 等一律放行给 Flutter 自带文本编辑快捷键，关闭输入框后 `onTextInputClosed` 再把焦点还给浮层；`Esc` 调 `finish()` 把标注合成进裁切图，经 `onFinished` 回写 `_annotated`，工具栏后续复制 / 置顶 / 保存自动带上标注。端到端脚本用窗口计数断言「标注前后始终只有 1 个 Flutter 窗口」。
- **马赛克是真实像素替换，不是半透明遮盖**：`mosaic.dart` 的 `buildMosaicRaster()` 把裁切图的 straight-RGBA 按 `block x block` 求**算术平均**降采样成小位图（边缘非整除的格子只平均真实存在的像素，绝不越界），经 `ui.decodeImageFromPixels` 解码后由 `MosaicSource` 按 8 / 16 / 28 三档缓存。`MosaicAnnotation` 只存矩形 + 档位，`draw()` 用 `FilterQuality.none` 把小图对应区域放大回矩形——**一次 `drawImageRect`**；逐格 `drawRect` 在全屏打码时会有二十多万次绘制调用，这条路径不会。矩形用 `snapRectToGrid()` **向外**对齐整格，让源图采样坐标落在整数上、格子边界严格对齐，同时多盖一点敏感内容；`shifted()` 移动后同样重新对齐。源图在 `initState` 异步预生成，未就绪时 `draw()` 画不透明色块**失败即遮蔽**，绝不露出原像素。三档位图一直缓存，切换块大小不会让已画好的马赛克失效；`Annotation.draw()` 与 `ShotActions.composite()` 统一接收可选 `MosaicSource`，只有马赛克使用它，其余标注行为不变。widget test 用黑白条纹图实测：打码区相邻像素变成相同的 ~127 灰、未打码区仍是黑白条纹，证明合成进导出图的确实是被抹平的像素。
- **像素放大镜是纯 Dart 的最近邻重绘**：`app.dart` 把抓屏时的原始 straight-RGBA `Uint8List` 零拷贝交给 `SelectionScreen`，`MouseRegion.onHover` 只更新 `ValueNotifier<Offset?>`，避免整屏 painter 重建；`PixelLoupe` 用 `FilterQuality.none` 把光标附近像素放大 8×，附像素网格、中心像素高亮、十字准星和 `X/Y · RGB · #RRGGBB · 选区尺寸` 信息条，靠近屏幕边缘自动翻转。取色 / 裁剪 / 映射拆到不依赖 `dart:ui` 的 `loupe_math.dart`，可在普通 Dart VM 跑回归；放大镜用 `IgnorePointer` 包裹，不会吞掉框选或工具栏点击。默认开启，设置里可关。
- **两个浮层工具栏都贴选区右下角**：`selection.dart` 的 `selectionToolbarOrigin(area, view)` 与 `editor.dart` 的 `annotationToolbarOrigin()` 用同一套规则：474×58 / 730×92 的栏右边缘对齐选区右边缘，垂直方向优先 `area.bottom + 12`，空间不足翻到上方仍右对齐。两栏不再与左上角的模式切换/提示条重叠，因此宽屏上提示条保持 `top: 16`；仅在窄屏两栏确实可能相交时才下移到 `top: 78`。widget test 分别断言纯函数坐标与真实 `Positioned`，`verify_theme_dpi.py` 也从窗口右侧采样两块面板。
- **实时 DPI / 分辨率适配不需要重启**：`HWND_MESSAGE` 消息窗口**收不到** `HWND_BROADCAST`，所以 `system.rs` 在原生消息循环线程另建了一个隐藏但真实的顶层 `SunshotSystemWatcher` 窗口专门接收 `WM_DISPLAYCHANGE` / `WM_DPICHANGED` / `WM_DEVICECHANGE` / `WM_SETTINGCHANGE`，压一条 `{"type":"system"}` 事件（150ms 去抖）。Dart 侧三重感知：原生事件立即触发、每秒轮询、Flutter `didChangeMetrics()`。每次都重新读 `sunshot_screen_info()`，其 `sig` 由 `EnumDisplayMonitors` 得到的**每屏矩形 + `GetDpiForMonitor(MDT_EFFECTIVE_DPI)` + 显示器数量**组成——副屏改缩放时虚拟屏边界不变，只靠 `GetSystemMetrics` 会漏判。策略在纯 Dart 的 `ui_policy.dart`：`classifyDisplayChange()` 对「无变化 / 主界面刷新 / 截图中重启采集」分别给出 `none / refresh / restartCapture`；`layoutExportScale()` 始终用**实际布局宽 / 物理宽**算导出比例，不受缓存 DPI 影响。`windowctl.rs` 把首次进入 overlay 时缓存的主窗口矩形同时存成逻辑坐标，DPI 变化后用新 `dpr` 重算，否则「显示主界面」会还原出错误尺寸的窗口（这正是过去必须重启的原因）。截图正在进行时 650ms 去抖后重跑 `_startCapture(mode)`，用新边界重新冻结桌面。
- **浅色 / 深色主题跟随 Windows**：`system.rs` 用 `RegGetValueW` 读 `HKCU\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize\AppsUseLightTheme`（1=浅、0=深、-1=不可用则回退 `platformBrightness`）。三条路径都会重新读取：watcher 的 `WM_SETTINGCHANGE` / `WM_THEMECHANGED` 事件、1 秒轮询、以及设置里的模式切换。`MaterialApp` 同时提供 `theme` / `darkTheme` / `themeMode`，`home.dart` 里原先写死的 slate 色全部换成 `SunshotPalette` 主题化取色；`DwmSetWindowAttribute(DWMWA_USE_IMMERSIVE_DARK_MODE)` 由 Rust 同步设置原生标题栏，因此 C++ runner 不再在 `WM_DWMCOLORIZATIONCOLORCHANGED` 时把它重置回系统主题（否则会覆盖手动选择）。
- **自动复制与「复制后关闭」是两条独立路径**：`SelectionScreen._maybeAutoCopy()` 在「拖动结束 / 点选窗口 / 全屏确认 / 标注完成」后按选区指纹去重，用 post-frame 回调调 `_copy(automatic: true)`。`automatic` 分支**不调用 `onCopyDone()`**，只弹窗口内 toast，浮层保持打开以便继续标注 / 置顶 / 保存；手动 `Enter` / `C` / 工具栏按钮才遵循 `copyClosesWindow`。开关默认关闭，旧设置文件缺字段自动回退。
- **零第三方 Dart 插件**：只用 `package:ffi` 做原生内存分配。

---

## 环境要求

- Windows 10/11 x64
- Flutter 3.29+（Dart 3.7+），已启用 Windows 桌面支持
- Rust 1.70+（`cargo` 在 PATH 中）
- Visual Studio 2019 / 2022 / 2026，安装 **「使用 C++ 的桌面开发」** 工作负载（MSVC + Windows 10/11 SDK + CMake + Ninja）

## 构建

### 方式 A：标准命令（推荐在只装了 VS2019 / VS2022 的机器）

```bat
flutter pub get
flutter build windows --release
```

产物：`build\windows\x64\runner\Release\sunshot.exe`

CMake 用 `add_custom_target(... ALL)` 在**每次构建**都执行 `cargo build --release --manifest-path native/Cargo.toml`，把 `sunshot_native.dll` 暂存后由 install 规则拷到 exe 同目录（另保留链接后的 POST_BUILD 拷贝作双保险）。不能只依赖 POST_BUILD：只改 Rust 源码时 Ninja 不会重新链接 exe，POST_BUILD 会被跳过，导致交付目录残留旧 DLL。

### 方式 B：通用脚本（本机 / 多版本 VS 共存时）

Flutter 3.29 只认识 VS2019(16.x) 和 VS2022(17.x)。若机器最新实例是 VS2026(18.x)，`flutter build windows` 会错误地回退到 `Visual Studio 16 2019` 生成器并报 "could not find any instance of Visual Studio"。此时用：

```bat
set FLUTTER_ROOT=D:\05.Library\flutter3.29
tools\build-windows.bat
```

脚本会：用 `vswhere` 找真正带 VC 工具集的 VS → 手工设置 MSVC/SDK 的 `PATH`/`INCLUDE`/`LIB`（不依赖 `vcvars64.bat` / 注册表）→ `flutter assemble` 生成 AOT 与引擎产物 → 用 Ninja 配置并编译 → **显式执行一次 `cmake --install --config Release`**。最后一步不是冗余：`flutter_assemble` 把 AOT 写到 `build\windows\app.so`，而 Ninja 的 `install` target 在只改 Dart 源码时可能被跳过，导致交付目录 `data\app.so` 还是旧的（exe 会静默运行旧代码）。显式 install 是幂等的，能保证交付的 AOT 与源码一致。

产物：`build\windows\manual\runner\sunshot.exe`

> ⚠️ 链接前必须确保没有正在运行的 `sunshot.exe`（托盘常驻的旧实例会锁住 exe / DLL，导致 `LNK1104`）。先在托盘菜单点「退出」再构建。

> 运行目录里必须同时存在 `sunshot.exe`、`sunshot_native.dll`、`flutter_windows.dll`、`icudtl.dat` 和 `data\`（`data\app.so`、`data\flutter_assets\`）。整目录拷贝即可绿色分发。

> 图标一致性：`tools/make_app_icon.py` 是唯一图标源，同时生成 `windows\runner\resources\app_icon.ico`（exe / 任务栏 / 窗口图标）和 `native\src\tray_icon.rs`（托盘图标像素）。不要手改这两个生成文件；改图标后重跑脚本并重建 exe。可用 `python tools\verify_app_icon.py` 校验 ICO 的 32×32 帧、Rust 托盘像素与 exe 内嵌图标完全一致。

### 单独编译 Rust

```bat
cd native
cargo build --release
```

> 若 `~/.cargo/config` 配了第三方镜像、导致 `cargo build` 长时间卡在「更新索引」，可临时指定一个干净的 `CARGO_HOME`（`registry` 目录用 junction 指回原缓存）并加 `--offline`。本项目只依赖 `windows-sys 0.48`，离线缓存通常已足够。

### 生成便携下载包

完成 Release 构建后执行：

```bat
python tools\make_portable.py
```

脚本会先核对交付目录的 `data\app.so` 与刚生成的 `build\windows\app.so` **SHA256 一致**（防止把旧 AOT 打进包），再把 `sunshot.exe` / `flutter_windows.dll` / `sunshot_native.dll` / `data\` / `native_assets.json` 复制到干净的 `build\portable\Sunshot\`，加入 `portable.txt` 标记与中文 `README.txt`（运行、快捷键、便携配置、开机自启、卸载、VC++ 运行库、文件清单），最后产出：

- `dist\Sunshot-<version>-portable-win-x64.zip`（主下载包，Windows 资源管理器可直接解压）
- `dist\Sunshot-<version>-portable-win-x64.7z`（检测到 7-Zip 时额外生成，体积更小）
- `dist\SHA256SUMS.txt`

CMake 中间文件、`cmake_install.cmake`、旧压缩包、`.pdb` / `.log` 一律排除；压缩包内所有条目都在单个 `Sunshot\` 目录下。`dist\` 与 `build\portable\` 已加入 `.gitignore`，不会误提交二进制。解压后删除 `portable.txt` 即可把配置改回 `%APPDATA%`；整目录删除即卸载（若开启过开机自启，先关开关）。

### 回归验证

```bat
flutter test test\annotation_text_backspace_test.dart
flutter test test\settings_autostart_test.dart
flutter test test\hotkey_recorder_prtsc_test.dart
flutter test test\mosaic_annotation_test.dart
dart tools\verify_png_dpi.dart
dart tools\verify_hotkeys.dart
dart tools\verify_magnifier.dart
dart tools\verify_mosaic.dart
dart tools\verify_display_theme.dart
python tools\verify_clipboard.py
python tools\verify_pin_menu.py
python tools\verify_autostart.py
python tools\verify_prtsc_hotkey.py
python tools\verify_portable_package.py
python tools\verify_behavior.py
python tools\verify_theme_dpi.py
python tools\verify_save_dialog_visible.py
```

- `annotation_text_backspace_test.dart`：在**真实** `SelectionScreen` / `InlineEditor` widget 树上走完整路径（`A` → 文字工具 → 点击画布 → 输入 `abc` → `Backspace`），断言输入框确实拥有键盘焦点（`annotationTextInput`）、退格删的是字符而不是标注、`Delete` 不破坏文本、`Esc` 关闭输入框后焦点回到 `captureOverlay` 且第二次 `Esc` 仍能完成标注。这是「标注文本框无法退格」的守门测试，纯键盘注入不可用的自动化会话里也能跑。
- `settings_autostart_test.dart`：`launchAtStartup` 默认值、JSON 往返、旧设置文件 / 损坏字段回退，以及开发构建目录不被误判为便携模式。
- `hotkey_recorder_prtsc_test.dart`：在真实 `showHotkeyRecorder` 对话框上验证 `Ctrl + Print Screen` 一键选择、修饰键 chip 组合、`Win + Print Screen` 被禁用、清空修饰键禁用按钮、普通键 `Ctrl+A` 录制不受影响，以及 **PrtSc 的 `KeyUpEvent` 仍能还原组合**。
- `mosaic_annotation_test.dart`：在真实 `SelectionScreen` / `InlineEditor` 上验证马赛克工具按钮、`M` 快捷键（文字输入框内不抢键）、拖动生成网格对齐的 `MosaicAnnotation`、撤销 / 重做 / 移动对齐；再在真实引擎里解码三档降采样位图，**用 `ShotActions.composite` 烧录后读回像素**：黑白条纹在打码区变成相同的 ~127 灰且不透明，未打码区仍是条纹。
- `verify_png_dpi.dart`：`pHYs` 注入不改动任何像素、CRC 正确。
- `verify_hotkeys.dart`：纯 Dart 校验 MOD/VK 映射、组合键标签、冲突检测、设置 JSON 往返与损坏回退；另覆盖 PrintScreen 键识别、`Ctrl + Print Screen` 标签 / 往返 / 可分配、`Win + Print Screen` 被拒绝。
- `verify_magnifier.dart`：纯 Dart 校验放大镜取色、越界裁剪、边缘对齐的放大映射、HEX 格式，以及 `magnifier` 设置的 JSON 往返与旧文件回退。
- `verify_mosaic.dart`：纯 Dart 校验块平均色（不是取单像素）、四通道算术平均、边缘非整除格子只算存在的像素、1920×1080 / 16px → 120×68 的维度、高频条纹被抹成中灰，以及 `snapRectToGrid()` 的向外对齐 / 反向拖拽 / 已对齐不变 / 极小拖拽仍覆盖整格。
- `verify_display_theme.dart`：纯 Dart 校验主题模式解析 / 手动覆盖、两个新设置字段的 JSON 往返与旧文件回退、显示快照比较（分辨率 / 主屏 DPI / 副屏签名）、导出缩放比、`none / refresh / restartCapture` 三种 DPI 变化决策，以及**浮层浅/深两套调色板**的表面亮度、面板/文字对比度、强调色对比度、不透明度与放大镜底色差异。
- `verify_clipboard.py`：直接加载交付 DLL，实测剪贴板五种格式、全分辨率尺寸、DPI 元数据与像素逐字节一致（**会覆盖当前剪贴板内容为测试图案**）。
- `verify_pin_menu.py`：直接加载交付 DLL 启动原生托盘线程并创建置顶窗口，用 `PrintWindow` 读取**置顶窗口自身的显示缓冲**实测浅蓝内框 / 深蓝外描边（不采样 DWM 合成后的桌面 DC，避免读到遮挡窗口而误判）、右键弹出可见的 `#32768` 菜单（注入失败时重试 2 次）、9 个菜单项，以及**菜单在 100ms 置顶 watchdog 运行期间仍排在图片之上**。
- `verify_autostart.py`：直接加载交付 DLL 真实读写 `HKCU\...\Run\Sunshot`——REG_SZ 类型、带引号的绝对路径、拒绝空路径、含空格目录与 `\\?\` 前缀剥离、禁用幂等；再用**真实 exe + 临时 APPDATA** 验证「设置 launchAtStartup=true → 启动时写注册表」「=false → 启动时删除」。开始先备份原值，`finally` 无条件恢复，不留注册表改动。
- `verify_prtsc_hotkey.py`：**不需要键盘注入**即可验证 PrintScreen 热链路——先用 `RegisterHotKey` 实测 `Ctrl / Alt / Shift / Ctrl+Shift / Ctrl+Alt / Ctrl+Win + PrintScreen` 六种组合都能注册、单独 `Win + PrintScreen` 返回 1409；再用**真实 exe + 临时 APPDATA**（`settings.json` 里 `hotkeys[0] = {mods:2, vk:0x2C}`）证明「设置文件 → Dart → FFI → Rust」整条链路把 `Ctrl + PrintScreen` 注册上了（本进程二次注册同组合必须失败 1409）；再加载交付 DLL 调 `sunshot_set_hotkeys(2, VK_SNAPSHOT, …)` 做同样的所有权断言且无 `hotkey_failed` 事件；最后把 `Win + PrintScreen` 设进去，断言失败会作为 `hotkey_failed` 事件回报给 Dart。脚本会先通过托盘优雅退出旧实例（重编译后本来就需要重启），并备份 / 恢复 HKCU Run 值。
- `verify_portable_package.py`：解压 `dist\` 里最新的 zip，断言 CRC / 文件清单 / 无构建残留 / 单目录结构，然后在**解压出来的目录**里预置 `settings.json(launchAtStartup=true)` 并真实启动 exe：注册表必须指向解压后的 exe，且独立 `APPDATA` 中**不生成** settings.json（证明便携标记生效）。同样备份并恢复注册表、托盘优雅退出、清理临时目录。
- `verify_behavior.py`：启动真实 `sunshot.exe` 做端到端验证——新 C ABI 导出、启动隐藏在托盘、托盘恢复主界面、**自定义热键 `Ctrl+Alt+F9` 真的能触发截图**、**用 GDI 回读真实屏幕像素，断言截图浮层确实画出了冻结画面（非黑比例 > 25%），且放大镜 hover 后依然不黑**、`A` 进入就地标注后窗口数仍为 1，标注模式 `Backspace` 与**马赛克快捷键 `M`**（同时验证全屏 3840×2160 裁切图的三档降采样位图预生成）都不让浮层崩溃，第一次 `Esc` 不关闭浮层、第二次才关闭、复制后浮层关闭并回到托盘、剪贴板仍是 3840×2160 + 192 DPI，最后验证**二次启动立即退出且不产生第二个托盘图标**。脚本为子进程使用临时 `APPDATA`，不会改动用户设置；但**会覆盖剪贴板**，且要求运行前没有其它 `sunshot.exe` 实例。

- `verify_theme_dpi.py`：启动真实 `sunshot.exe`，直接读回**屏幕像素**验证：跟随 Windows 深色→浅色切换时同一进程界面亮度从 ~35 变成 ~247 且原生标题栏同步切换（无需重启）、手动锁定浅色能压过系统深色、**截图浮层工具条与就地标注编辑器面板也跟随主题**（浅色 ~246 → 深色 ~49；其中 x=500 逻辑像素的采样条只被 730px 宽的标注工具栏覆盖，可区分于 474px 宽的选区工具栏）、自动复制开关打开时**不按任何键**剪贴板就被写入且浮层保持打开、开关关闭时确认选区不写剪贴板、以及 `WM_DISPLAYCHANGE` 通知后冻结浮层依然正常渲染。脚本会**临时修改并在 finally 中恢复** `HKCU\...\Personalize\AppsUseLightTheme`，子进程使用临时 `APPDATA`；要求运行前没有其它 `sunshot.exe`，且会覆盖剪贴板。
- `verify_app_icon.py`：校验 `app_icon.ico` 的 32×32 帧与托盘像素逐字节一致、`native/src/tray_icon.rs` 是同一份像素、托盘 HICON 已改用生成数据、Runner.rc / win32 窗口仍引用该 ICO；交付 exe 存在时还会用 `ExtractIconExW` 读回内嵌图标，确认 exe 资源里的图标没有停留在旧版。
- `verify_save_dialog_visible.py`：合成一个与截图浮层同类名 / 标题的全屏置顶窗口，直接调交付 DLL 的 `sunshot_save_dialog`，断言「另存为」窗口可见且被提升到置顶层、浮层在对话框期间临时隐藏并降级、关闭后浮层按原矩形和置顶状态恢复。直接加载 DLL，不依赖前台或键盘注入。

> ⚠️ 五点自动化环境说明（都不是软件缺陷）：① 验证进程必须调用 `SetProcessDPIAware()`，否则 200% 缩放下的 `SetCursorPos` 坐标会被虚拟化；② Flutter Windows 引擎消费的是 Pointer 输入消息，在当前非交互自动化会话里 `SendInput` / `mouse_event` / 甚至直接 `PostMessageW(WM_LBUTTONDOWN)` 都**不会**产生任何 Flutter 手势回调（`WM_MOUSEMOVE` / hover 和键盘事件则正常）。因此端到端脚本用 `C/A/P/S/R`、`Enter`、`Esc` 这些**与工具栏按钮共用同一 Dart 回调**的单键快捷方式驱动，放大镜几何另由纯 Dart 脚本覆盖；真实物理鼠标点击不受影响。完全没有前台窗口的会话里合成鼠标会被整体过滤，`verify_pin_menu.py` 重试后会退化为向置顶窗口直接投递 `WM_RBUTTONUP`（同一个 Win32 处理函数，菜单项数与 Z 顺序仍完整校验）；③ GDI `BitBlt` + `CAPTUREBLT` **可以**读回 overlay 画面。若屏幕回读全黑，那是真实的渲染缺陷而不是「GPU 画面读不回」——`SelectionScreen` 的 `Stack` 曾因一个非 positioned 子项塌陷成 0×0，导致 `CustomPaint` 拿到空画布、只剩 `Scaffold` 黑底，而 `IsWindowVisible()` 依旧为 true。上面那条屏幕像素断言就是为了拦住这类回归；④ 后台自动化进程**无法直接抢到前台窗口**：若屏幕上有其它应用（如浏览器）遮挡，GDI 回读会采到那个窗口而不是 Sunshot，`keybd_event` 也会送错窗口。因此屏幕采样前把测试窗口临时置顶（`SetWindowPos(HWND_TOPMOST)`，退出时撤销），发送窗口快捷键前用 `AttachThreadInput` + 合成 `ALT` 解锁 `SetForegroundWindow` 并重新激活，否则会出现「Esc / A 全部没反应」的假失败；⑤ 某些自动化 / RDP 会话会进入**完全没有前台窗口**的状态（`GetForegroundWindow() == 0`，`SetForegroundWindow` / `AttachThreadInput` / 合成 ALT 均返回失败）：此时 `keybd_event` 不会生成 `WM_HOTKEY`、GDI 屏幕回读全黑，依赖键盘注入与屏幕像素的 `verify_behavior.py` / `verify_theme_dpi.py` 会失败，但托盘 `WM_COMMAND`、剪贴板、`PrintWindow` 与 `flutter test` 仍可用（实测托盘 `CMD_FULL` 能弹出 3840×2160 浮层、进程存活，且 Sunshot 的全局热键确实已注册）。这类 FAIL 是会话限制，换到有交互前台的桌面重跑即可；`PrintWindow` 对 Flutter 的 GPU 窗口同样读不到像素，浮层渲染请用 GDI 屏幕回读在交互会话里验证。`verify_autostart.py`、`verify_portable_package.py` 与 `verify_prtsc_hotkey.py` 只依赖注册表 / 进程 / 托盘 `WM_COMMAND` / `RegisterHotKey`，**不依赖前台与屏幕像素**，因此在这种会话里依然可以全绿。

---

## 使用

1. 启动 `sunshot.exe`，**默认直接进入托盘、不弹主窗口**，托盘出现图标和气泡提示。左键图标或右键 →「显示主界面」打开启动面板；关闭面板即再次隐藏，进程继续常驻。
   > ⚠️ 重新编译 / 覆盖 DLL 后必须**在托盘菜单点「退出」彻底结束旧进程**，再启动新 exe。托盘常驻的旧进程一直加载着旧 DLL，且会与新实例争抢主窗口，造成置顶层级、浮层显示等诡异现象。
2. 若用的是便携包：解压到可写的普通目录（别放 `C:\Program Files`），双击 `sunshot.exe` 即可，无需安装 / 管理员权限；配置写在程序目录的 `settings.json`，卡片底部会显示当前配置路径。主界面「常规设置」可切换**开机自动启动**、**启动时最小化到托盘**、**复制后自动关闭浮层**、**框选完成自动复制到剪贴板**、**区域截图显示放大镜**、剪贴板画质；「外观与显示」可选**跟随 Windows / 浅色 / 深色**并实时查看虚拟桌面分辨率、缩放与 DPI；「自定义快捷键」点按钮后直接按组合键即可改三种截图热键（`PrintScreen` 组合请在录制框下半部分勾选修饰键后点按钮，例如 `Ctrl + Print Screen`），改动立即生效并保存，托盘菜单同步更新。主题、分辨率、DPI 缩放与插拔显示器的变化都实时生效，**不需要重启**。程序是单实例：重复启动只会把已有实例的主界面唤出来，不会多出托盘图标。
3. 按热键（默认 `Ctrl+Shift+A`）、点面板卡片或托盘菜单开始截图，屏幕会被「冻结」并变暗。
4. 拖动框选，或切到「窗口选取」后把鼠标移到目标窗口上点击；工具栏出现在选区下方靠右。自由框选确认后，**在选区内部按住左键拖动可整体移动选择框**，工具栏、自动复制和后续标注 / 置顶 / 保存都会按新位置更新。
5. 若开启了「框选完成自动复制到剪贴板」，**选区一确认就已写入剪贴板**，可直接去粘贴；浮层会保留，仍能继续下面的操作（标注完成后会自动再复制一份带标注的图）。直接点 **复制 / 置顶 / 保存**（或按 `C` / `P` / `S`），或点 **标注**（`A`）**在当前选区里就地添加**文字、线框、箭头、画笔、**马赛克**等——不会打开新窗口、不会切换页面，冻结画面和选区边框都保持原位；马赛克按 `M` 或点工具条按钮切换，拖动框选打码区域，工具条上的滑块切换 8 / 16 / 28 px 三档块大小，拖动时即可看到真实像素化预览；选「文字」后工具条原颜色/粗细位置会变成字体、字号（12–64px）、粗体、斜体和文字颜色下拉/开关，先设置再点击画面输入，每段文字各自保存样式；标注工具条上的「完成」会**直接复制标注后的图片**（与原「复制」按钮一致，原按钮已移除），按 `Esc` 完成标注并回到选区工具栏，此后复制 / 置顶 / 保存都会带上标注；点「保存」会弹出 Windows「另存为」对话框，并记住上次目录。手动点「复制」或按 `Enter` 后，图片写入剪贴板并**立即关闭截图窗口回到托盘**，托盘气泡提示「已复制图片到剪贴板」；需要留在浮层继续操作可在设置里关掉该开关（自动复制始终保留浮层）。选区角标显示的是**保存 PNG 的尺寸**（逻辑像素）；复制到剪贴板会保留全部物理像素并附带 DPI 信息，因此粘贴后文字更清晰。
6. 若某个应用不读 DPI 信息、粘贴后图片明显偏大，在启动面板关掉「剪贴板保留原始分辨率」，即恢复为按屏幕尺寸复制。该开关对工具栏复制和置顶图片右键复制同时生效。
7. 点 **置顶** 后选区浮层立即关闭，桌面上只留下图片这一个独立窗口：主窗口直接隐藏到托盘，**不会恢复成带标题栏的默认窗口**。图片带一圈**浅蓝色边框**便于和桌面区分（只影响显示，不影响复制 / 保存的像素）。此时图片就在所有普通窗口之上：**在图片任意位置按住左键即可自由拖动**，可拖到任意显示器；滚轮缩放、`Esc` / 双击关闭、右键菜单（复制、保存 PNG、切换置顶、放大/缩小、恢复原始尺寸、关闭）。
8. 再次截图时，所有置顶图片会先临时隐藏，退出截图浮层后自动恢复；`Esc` 或工具栏「关闭」结束，窗口隐藏回托盘。

## 已知限制

- 仅支持 Windows（Rust 侧全部是 Win32 API）。
- 开机自启写入的是**绝对路径**：便携包整体移动到新目录后，Windows 登录时仍会先尝试旧路径；只要手动启动一次，新路径就会自动写回注册表。若企业策略禁止写 `HKCU\...\Run`，开关会保持原状并提示失败（可改用任务计划程序或「启动」文件夹快捷方式）。
- 便携模式需要程序目录可写（配置存 `settings.json`）；放在受保护目录时设置会保存失败并只在内存生效。
- 抓屏使用 GDI `BitBlt` + `CAPTUREBLT`，能覆盖绝大多数窗口；受硬件保护的内容（部分 DRM 视频、以管理员权限运行的 UWP 安全界面）可能被黑屏——如需覆盖可后续替换为 Windows.Graphics.Capture。
- `PrintScreen` 可能被系统「截图工具」占用；此时主界面会给出「被其他程序占用」的提示，其余热键不受影响，也可在设置里关掉 PrtSc。Windows 不为该键发送按下消息，因此它**不能像普通键那样直接录制**，须用录制框里的修饰键组合按钮（见「快捷键」一节）；`RegisterHotKey` 对系统预定义的裸 `PrintScreen` 只在应用窗口位于前台时才能覆盖，托盘常驻时若发现裸 PrtSc 被系统截图工具截走，改用 **带修饰键的 `Ctrl + Print Screen`** 反而更可靠（它是独立的自定义热键，不与系统默认项竞争）。
- 自定义热键**必须带至少一个 `Ctrl / Alt / Shift / Win`**：不带修饰键的全局热键会拦截普通输入，录制界面会拒绝（裸 PrtSc 由独立开关提供）。个别被系统保留的组合（`Win + L`、`Win + Print Screen`）在设置阶段就会被拦下；`Alt + Print Screen` 是 Windows「复制活动窗口」的历史快捷键，虽可注册但可能与系统行为冲突，建议优先用 `Ctrl + Print Screen`。
- **保存的 PNG** 按逻辑像素缩小（这是「尺寸保持住」的取舍）；剪贴板不受影响，始终可选全分辨率。需要保存全分辨率原图时把 `lib/shot_actions.dart` 里 `ShotActions.outputScale` 固定为 `1.0`。
- 少数完全忽略 DPI 元数据的应用会把全分辨率剪贴板图按 96 DPI 显示（看起来约 2 倍大）；此时用面板上的复制画质开关切换到「屏幕尺寸」模式即可，代价是回到降采样后的清晰度。
- 置顶图片的右键「保存为 PNG」通过事件队列交给 Dart 写文件，文件落在 `图片\Sunshot`；托盘退出时不会自动清理已置顶窗口之外的缓存数据。
