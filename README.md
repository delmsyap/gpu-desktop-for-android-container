# 手机上的硬件加速 Linux 桌面

## 2026-10-27 当前 GPU 状态

当前验证版本为 Mesa **27.0.0-devel-20261025**（`6f90e92dfd`），Ubuntu Noble arm64 官方包 SHA256：`0d3928ac6dd102c864311167c0585ce5632b2e4e456985d94b8ab9fdea2339f8`。恢复脚本默认此版本并在解包前校验，六个 Mesa 核心包继续 apt hold。

- 同条件旧26→新27→旧26，原生GL视频黑帧为14/240→0/240→14/240。安装后GL/Vulkan双显示短测通过；下文旧黑帧实验保留为历史，不再表示新版仍有同一故障。不能只凭该对照将修复唯一归因到某一个提交。
- 原生KGSL现为GL4.3/GLES3.2，Zink仍GL4.6。上游为KGSL缓存一致性关闭persistent coherent mapping，缺GL_ARB_buffer_storage；不伪造版本。
- VNC原生Vulkan仍需`MESA_VK_WSI_DEBUG=sw`；星火GPU合成花屏及patched picom/XRender兼容措施继续保留。
- use1/use2按现役显示服务选择驱动，尊重软件请求，use2只撤销helper自己设置的WSI。最终软件与WSI分流独立离线复核28/28通过。
- GPU渲染通过不等于视频硬解；TermuxVA宿主未部署。小窗/息屏系统调度、手机最终VNC画面与60fps仍待验。
- 本机共享显示/零拷贝仅为独立实验，未接入当前生产桌面。


**简体中文** | [English](docs/en/README.md)

---

把一台 Android 手机变成能跑 **GPU 硬件加速 XFCE 桌面**的 Linux 机器：Termux 宿主 + proot Ubuntu 24.04 容器，**VNC 与 Termux:X11 两套显示同时在线**，OpenGL 走 Adreno KGSL 原生路径（不经 zink 翻译），Vulkan 走 Turnip。

这个仓库不是驱动本身，而是**驱动之上那一层**：显示服务怎么起、GPU 环境变量怎么配、Electron 应用为什么看不到显卡、以及怎么让这些改动在 `apt upgrade` 和应用商店更新之后依然活着。

> [!NOTE]
> 所有结论都来自 **Redmi K90（标准版）** 实测，不是照抄文档。跑不通的地方在「[已知问题](#已知问题)」里如实写明，没有藏。

---

## 特性

- **双显示并存** —— `:1` TigerVNC（可后台常驻、可远程接入）与 `:2` Termux:X11（本地低延迟直出）各自独立会话、独立 D-Bus 总线，互不干扰，可同时开两套桌面。
- **Adreno 原生 OpenGL** —— `MESA_LOADER_DRIVER_OVERRIDE=kgsl` 直出，省掉 zink 的 GL→Vulkan 翻译开销。
- **Turnip Vulkan** —— Adreno 8xx 上可用；VNC 侧 swapchain 的绕法见下文。
- **Electron 全版本 GPU 通用解法** —— 本仓最独特的部分。用 `LD_PRELOAD` 补出 Chromium 需要的 PCI 设备枚举，再**按 Chromium 大版本自动分档**下参数，一套脚本覆盖市面上各版本 Electron 应用。
- **用户级防更新覆盖** —— 改动一律落在 `~/.local/lib/` 与 `~/.config/`，`/usr/local/bin` 只放软链。`apt upgrade`、应用商店自更新都冲不掉，删掉对应目录即完全回退，绝不动 dpkg 管辖的文件。
- **一键部署** —— 宿主侧与容器侧分两段脚本，新机器照着跑即可重建。

---

## 兼容性

| 设备 | SoC | GPU | 容器 | OpenGL | Vulkan | 备注 |
| :-: | :-: | :-: | :-: | :-: | :-: | :-- |
| **Redmi K90（标准版）** | 骁龙 8 Elite | **Adreno 830v1** | proot Ubuntu 24.04 | ✔ kgsl 原生 | ✔ Turnip | 本仓全部结论的来源(2026-09 在用; GPU 型号取自 glxinfo/vulkaninfo 实测) |
| **Redmi K60** | 骁龙 8+ Gen 1 | **Adreno 725** | proot Ubuntu 24.04 | ✔ zink | ✔ Turnip | 早期形态，配方已不同，见下 |

> [!IMPORTANT]
> **K60 时代的老配方在 Adreno 830 上是错的。** 当年 VNC 侧靠「zink 四件套 + `-rendernode /dev/kgsl-3d0` + `+iglx`」，现在 kgsl 后端成熟后应当直起 `Xvnc` 并走 kgsl 原生路径。仓库里的脚本注释保留了两代配方的对照，迁移时按注释走，别把旧变量原样抄过来。

驱动本身请用 [**lfdevs/mesa-for-android-container**](https://github.com/lfdevs/mesa-for-android-container) 的 Release，本仓不重复造。

Questing ARM64 的 Mesa 27 安装、校验与回滚步骤见[专用文档](docs/mesa-installation.md)。

---

## 宿主侧：Termux 与 Termux:X11

这一段的坑比容器内多，且几乎没有文档。

### ZeroTermux 自签名的连锁后果

本项目（Redmi K90（标准版））宿主用的是 **ZeroTermux**（Termux 的第三方分支）。它用自己的签名打包，于是：

> [!WARNING]
> **官方 Termux 插件一律装不上**，报 `INSTALL_FAILED_SHARED_USER_INCOMPATIBLE (-8)`。
> 因为 Termux 系插件与主程序共享 `sharedUserId`，Android 要求两者签名一致。官方 Termux:X11 APK 是官方签名，ZeroTermux 是自签名，**签名不匹配 → 系统直接拒装**，这与 APK 本身是否损坏无关。

对策二选一：

1. 用 ZeroTermux 自己分发的配套插件（签名一致）；
2. 整套换回官方 Termux，再装官方 Termux:X11。

**不要**试图用 `adb install -r`、降级安装或改包名绕过——`sharedUserId` 的签名校验在包管理器层，绕不过去。

### 启动脚本落在哪

宿主侧入口 `start.sh` **必须放在 Termux 家目录**（容器外），因为它的职责就是把容器拉起来。容器内那份是副本，**两份会随时间漂移**——本项目就踩过：容器内副本 3922 字节、宿主真身 9033 字节，改错了那份，结果 1M 上下文头的配置怎么改都不生效。

`termux/01-termux-bootstrap.sh` 里加了**自愈软链**：每次启动都检查宿主家目录下的脚本是否指向容器内的规范版本，不一致就 `ln -sf` 重建，从根上消除"改了副本"这类问题。

### Termux:X11 侧的显示

`files/vnc/startx11` 负责拉起 `:2`：清理陈旧 X socket、起 `termux-x11`、起独立 D-Bus 会话总线、起 XFCE，最后同步光标设置。脚本里有一道曾经存在的 `xdpyinfo` 探活门**已被移除**——实测它从没拦到真问题，反而会把正常的桌面误判成失败挡掉。

---

## GPU

### 基本环境变量

```bash
MESA_LOADER_DRIVER_OVERRIDE=kgsl     # OpenGL 走 Adreno 原生, 不经 zink
```

### VNC 侧 Vulkan swapchain

`:1` 上 Vulkan 程序建 swapchain 会失败，根因是所用 Xvnc 缺少 `miSyncShmScreenInit`（DRI3/同步扩展初始化）。

打过补丁的 Xvnc 能修好，但实测**整体慢 3.4 倍**，不划算。当前采用的绕法是让 WSI 走软件路径：

```bash
MESA_VK_WSI_DEBUG=sw
```

Vulkan 计算与离屏渲染仍是硬件，只有呈现这一步软件化，代价远小于换 Xvnc。

---

## Electron 应用的 GPU：按版本分档

这是本仓最花力气的部分。

### 问题

proot 容器里**没有 PCI 设备节点**。Chromium 的 GPU 进程启动时要枚举 PCI 设备来识别显卡，枚举为空就直接判定"无 GPU"，于是无论传什么 `--use-gl` 参数都回落到软件渲染。

### 解法

`files/local-lib/electron-shim/fakepci.c` 用 `LD_PRELOAD` 拦截设备枚举，伪造出一条 Adreno 条目让 Chromium 认下去，随后它就会正常打开 `/dev/kgsl-3d0`（可在 GPU 进程里看到 `kgsl` fd）。

> [!TIP]
> aarch64 上写这类 shim，**务必 `#include <stdlib.h>`**。少了它，`getenv` 被当成返回 `int` 的隐式声明，64 位指针会被截成 32 位，表现是"读到的环境变量是乱码"，而且只在 arm64 上复现。

### 版本分档表

Chromium 各代对 `--use-gl` 的实现允许列表不同，一套参数不可能通吃。`files/desktop-env/electron-gpu.sh` 会读出应用自带的 Chromium 大版本（结果按 `路径|大小|mtime` 的 md5 缓存），自动选档：

| Chromium 主版本 | 档位 | 参数策略 | 实测结果 |
| :-: | :-: | :-- | :-- |
| **≤ 144** | `kgsl` | 不传 `--use-gl`，加 `--ignore-gpu-blocklist` | ✔ 真实硬件 GL，GPU 进程持有 kgsl fd |
| **≥ 145** | `swsafe` | 同上，另加 `--enable-unsafe-swiftshader` | 硬件失败时允许 SwiftShader 回退；不强制软件渲染 |
| **识别不出** | `safe` | 不传 `--use-gl`，加 `--ignore-gpu-blocklist` | 跟随 Chromium 自身判定 |

这是保守自动档，不代表硬件能力上限。当前 OpenBot 0.84.1 / Chromium 156 测试确认 `ELECTRON_GPU=kgsl` 使用 freedreno FD650、启用 GPU compositing，GPU 进程零崩溃；未验证帧率或 UI 正确性。

另有 `off` / `full` / `egl` 三档供手动排障。`ELECTRON_FAKEPCI=0` 可临时关掉 shim。

> [!CAUTION]
> **`--use-gl=egl` 看着人畜无害，实际有害。** 在 Chrome 120 上加了它，反而从真实硬件掉到 SwiftShader，并伴随 3 次崩溃。所以 `safe` 档的正解是**什么都不传**，让 Chromium 自己选。
>
> 另外 Chrome ≥ 125 起，软件渲染必须显式加 `--enable-unsafe-swiftshader`，否则直接拒绝启动软件后端。

---

## 用户级防更新覆盖

本项目的硬性约定，所有改动遵守：

| 放什么 | 放哪 | 为什么 |
| :-- | :-- | :-- |
| 脚本/shim 本体 | `~/.local/lib/<名>-shim/` | dpkg 不管这里，更新冲不掉 |
| 可执行入口 | `/usr/local/bin/<名>` → **软链** | 保持 PATH 可达，同时本体可随时替换 |
| 配置 | `~/.config/<名>/` | 同上，且删目录即完全回退 |

> [!WARNING]
> 写备份/采集脚本时注意：**`[ -f "$f" ]` 会跟随软链**。想跳过软链必须先 `[ -L "$f" ] && continue`，否则会把软链指向的真实文件（可能在 `/opt` 下、可能含敏感内容）一并收走。这个坑本项目踩过。

---

## 光标：为什么滑块拖到 48 以上没反应

XFCE「设置 → 鼠标 → 光标大小」在 Redmi K90（标准版） 上怎么拖都不变大。用 XFIXES `GetCursorImage` 读出实际像素才定位到双重原因：

1. **主题没有大图。** 本机装的四个光标主题（vintage / Adwaita / bloom / bloom-dark）内含图最大只有 **48px**，`XcursorLibraryLoadImage` 请求 64/96/128 一律回落 48。实测各档位：vintage `[24,32,48]`、bloom `[24,36,48]`、Adwaita `[24,32,48,64,96]`。
2. **`xfsettingsd` 不写 xrdb。** 它只管 XSETTINGS（GTK 应用读这个），不写 `Xcursor.*` 资源；而桌面根窗的光标是会话启动时定死的，改 xfconf 不会重设。
3. **两个 display 的 `xfconfd` 抢刷同一份 `xsettings.xml`。** 两套显示各有一个 xfconfd，都读写 `~/.config/xfce4/xfconf/xfce-perchannel-xml/xsettings.xml`，谁后写谁赢。更隐蔽的是 D-Bus：输入法脚本 autolaunch 出来的会话总线和 XFCE 全家用的不是同一条，于是系统里跑着两个 xfconfd。判据是 `_DBUS_SESSION_BUS_SELECTION_root_*` 这个 X 属性的 owner 指向谁 —— 修好后全系统 xfconfd 计数应为 1。
4. **`~/.icons/default/index.theme` 把回落链的根钉死了。** 这条最容易漏：它通常写着 `Inherits=<某个小主题>`，于是**任何主题里缺的光标名都掉到这里**拿 ≤48 的图，或者干脆找不到而退回 X 核心字体光标（固定小号）。所以"换了 hidpi 主题，还是有些光标不变大"就是这条。把它也改成 `Inherits=<你的 hidpi 主题>`。
   > 补完这条之后，连 Adwaita 请求 96 时 `left_ptr`/`default`/`pointer`/`text`/`xterm`/`watch`/`hand2`/`top_left_corner` 都能给到 96×96（补之前 `left_ptr` 只有 48，后三个完全找不到）—— 也就不必给每个主题都生成 hidpi 版。

对应两个工具：

- `tools/make-hidpi-cursor.py` —— 纯标准库，把主题内最大那档最近邻放大，生成含 24/32/48/64/96/128 六档的新主题到 `~/.icons/`。用最近邻而非插值，因为光标是硬边像素画，插值会糊边。
- `files/desktop-env/cursor-sync.sh` —— 读 xfconf → 写 xrdb → `xsetroot` 重设根窗光标。**只读 xfconf、不设 `XCURSOR_*` 环境变量**，这样 GUI 始终是唯一真源，不架空原生设置界面。

```bash
tools/make-hidpi-cursor.py vintage vintage-hidpi 24,32,48,64,96,128
files/desktop-env/cursor-sync.sh :1 :2
```

> [!NOTE]
> **改完大小要动一下鼠标**（移到桌面空白处再移回窗口）。已在指针下的窗口不会原地变 —— GDK 只更新 `GdkCursor` 对象，要等下一次 enter 事件触发 `gdk_window_set_cursor` 才把新 XID 挂上去。单变量实验 4/4：原地不动 3 秒不变，跨出跨回立刻变。这是 GTK/GDK 固有行为，不是配置问题；根窗/桌面是 0.2 秒立刻变的。

配套还需要一个**常驻看守**（`cursor-watch.sh`）：`cursor-sync.sh` 只在会话启动时跑一次，用户在 GUI 里改完就没人再同步了。看守监听 xfconf 变更，变化时对该 display 重新同步一次。

---

## 仓库内容

本仓只放**通用、可直接搬走复用**的部分。完整的一键部署脚本、各应用包装、这台 K90 的 `.desktop` 与包清单属于私人订制，不在这里。

```
README.md                                  全部实测结论(本仓主体)
files/desktop-env/
  gpu.sh                                   GPU 环境变量(kgsl / Turnip / WSI)
  electron-gpu.sh                          Electron 按 Chromium 版本自动分档
  cursor-sync.sh                           xfconf → xrdb → 根窗光标 同步
files/local-lib/electron-shim/
  fakepci.c                                LD_PRELOAD 伪造 PCI 枚举(核心)
tools/
  make-hidpi-cursor.py                     生成多档尺寸光标主题(纯标准库)
files/icons/
  README-光标主题重建.txt                    光标主题重建说明
```

> [!NOTE]
> 上面这些脚本可以单独拿走用，彼此不强耦合。`electron-gpu.sh` 与 `fakepci.c` 要配套；`cursor-sync.sh` 与 `make-hidpi-cursor.py` 要配套。

---

## 怎么用

```bash
# 1. 编译并安装 PCI shim
mkdir -p /root/.local/lib/electron-shim
gcc -shared -fPIC -o /root/.local/lib/electron-shim/fakepci.so files/local-lib/electron-shim/fakepci.c
cp files/local-lib/electron-shim/fake-pci-devices /root/.local/lib/electron-shim/

# 2. 安装启动脚本
mkdir -p /root/.config/desktop-env
cp files/desktop-env/gpu.sh files/desktop-env/electron-gpu.sh /root/.config/desktop-env/
cp files/local-lib/electron-shim/electron-wrap /root/.local/lib/electron-shim/

# 3. 按真实可执行文件路径启动 Electron 应用
DISPLAY=:0 /root/.local/lib/electron-shim/electron-wrap /path/to/app

# 4. 光标: 先造大图主题, 再同步到 X 层
tools/make-hidpi-cursor.py vintage vintage-hidpi 24,32,48,64,96,128
files/desktop-env/cursor-sync.sh :1 :2
```

### 完整示例：OpenBot (Electron, linux-arm64-unpacked)

OpenBot 是打包好的 Electron 应用。先按上面的步骤安装 shim 和启动脚本，再运行：

```bash
DISPLAY=:0 ELECTRON_SCALE=1 OPENBOT_DISABLE_GPU=0 ELECTRON_GPU=kgsl \
MESA_LOADER_DRIVER_OVERRIDE=kgsl EGL_PLATFORM=x11 LIBGL_ALWAYS_SOFTWARE=0 \
/root/.local/lib/electron-shim/electron-wrap \
/home/delms/openbot/dist/linux-arm64-unpacked/openbot --password-store=gnome-libsecret
```

要点：
- **`fakepci` 不可省。** `electron-wrap` 会加载它，供 Chromium GPU 进程读取 PCI 设备信息。
- 当前 OpenBot 0.84.1 / Chromium 156 报告 freedreno FD650、启用 GPU compositing，GPU 进程零崩溃；未验证帧率或 UI 正确性。
- **`ELECTRON_SCALE=1`** 关闭包装脚本默认的 1.5 倍缩放。**`OPENBOT_DISABLE_GPU=0`** 关闭 OpenBot 自身的 GPU 禁用标记。
- `DISPLAY=:0` 按 Termux:X11 配置 GPU 环境。`LIBGL_ALWAYS_SOFTWARE=0` 防止继承的软件渲染请求覆盖硬件档。
- **`--no-sandbox --disable-dev-shm-usage`** 是 proot 假 root 下的必备项(chrome-sandbox 需要 setuid root，`/dev/shm` 被绑成了 `/root`)。
- **`DISPLAY=:0`** 必须指向正在运行的 X 服务。

非致命噪声(可忽略)：`dbus` 连不上系统总线(`/run/dbus/system_bus_socket` 不存在)、keyring/登录相关警告，不影响应用启动。

桌面外启动时，`electron-wrap` 会从同一 `DISPLAY` 的 `xfsettingsd` 获取 XFCE 会话 D-Bus 地址，避免 Electron 自动创建独立会话总线。`openbot://` 注册走 XDG 桌面协议关联，不依赖系统 D-Bus。首次启动未注册时，可手动添加处理程序：

```bash
mkdir -p ~/.local/share/applications
cat > ~/.local/share/applications/openbot.desktop <<'EOF'
[Desktop Entry]
Type=Application
Name=OpenBot
Exec=/usr/bin/env ELECTRON_SCALE=1 OPENBOT_DISABLE_GPU=0 ELECTRON_GPU=kgsl MESA_LOADER_DRIVER_OVERRIDE=kgsl EGL_PLATFORM=x11 LIBGL_ALWAYS_SOFTWARE=0 /root/.local/lib/electron-shim/electron-wrap /home/delms/openbot/dist/linux-arm64-unpacked/openbot %u
Terminal=false
NoDisplay=true
DBusActivatable=false
MimeType=x-scheme-handler/openbot;
EOF
xdg-mime default openbot.desktop x-scheme-handler/openbot
update-desktop-database ~/.local/share/applications
```

用 `xdg-mime query default x-scheme-handler/openbot` 检查当前处理程序。`electron-wrap` 还会加载 `/root/.config/desktop-env/gpu.sh` 和 `electron-gpu.sh`，注入 Chromium 基础参数及 GPU 配置，再执行应用。系统 D-Bus 本身仍未由本仓启动；依赖系统总线的 keyring 功能可能不可用。

--- 

## 视频播放：旧版黑帧与围栏调查（Mesa27修复前）

走 GPU 呈现时视频会整帧全黑。定位这件事的难点在**判据**——`xwd`/`XGetImage` 抓到的黑，到底是真黑还是抓帧伪影？

解法是一个**活体时钟**：在同一次 `XGetImage` 里，视频区旁 20px 放一个纯 Xlib `XFillRectangle` 画的覆盖窗，每 16ms 换一次自校验码（上行码 + 下行反码），**完全不碰 GPU/DRI3/dmabuf**。时钟码新鲜而视频区 100% 黑 ⇒ 黑是真的；时钟也黑或陈旧 ⇒ 抓帧伪影。

用这个判据测出来：

| 呈现路径 | 黑帧事件 / 抽样 |
| :-- | :-: |
| mpv GL（`opengl`/`x11egl`）+ kgsl | **29/120、29/120、33/120**（整窗全黑，偶尔画到一半） |
| mpv Vulkan（`x11vk`） | 0 |
| mpv zink | 0 |
| mpv + `LIBGL_DRI3_DISABLE=1` | **26/120 —— 对黑帧完全无效** |
| mpv + `vblank_mode=1/3` | 0，但**画面冻成 2.0fps，不可用** |
| VLC `--vout=gl` | 0 黑帧，但 **72/320 帧原地不动**，CPU 64% |
| VLC `--vout=xcb_x11` | 0，CPU 19~43% |

**根因：X 服务端读到了还没画完的 buffer。** 只有 GL + kgsl 这条 present 路会黑；Vulkan 在两种服务端上都干净。`xcb` trace 显示 GL 路径**一次都不调 `fence_from_fd`**。黑帧形态也吻合——大量整帧全黑（渲染器先 `glClear`）加少量"画到一半"，撕裂恒为 0。

**不是** Mesa 在 swap 时清屏：如果是，那 Termux:X11 侧的原生 Vulkan DRI3 也该黑（同一个 Mesa、同一个 GPU），实测 0/320。

对策：让上屏走有围栏的那条路。有 `vo` 开关的用最省的（mpv → Vulkan `x11vk`，VLC → `xcb_x11`）；没开关的 GL 应用用 `MESA_LOADER_DRIVER_OVERRIDE=zink`；VNC 上一律补 `MESA_VK_WSI_DEBUG=sw`。修后 6 组 × 320 帧**全 0 事件**，帧率 23.9~24.0（素材 23.98）。

> [!TIP]
> 顺带纠正一个容易误判的现象：VLC 在 VNC 上的"区块刷新"**不是黑块，是重复帧**。

---

## VNC 上视频卡顿：瓶颈在 `CompareFB`，不在应用也不在带宽

在手机上用 VNC 看视频只有 2 fps，而播放器自报满帧不丢帧。

排查时有个陷阱值得单说：**测 Xvnc 的 CPU 必须有客户端连着**。TigerVNC 无客户端时既不做帧缓冲比较也不编码，此时看到的 `Xvnc CPU ≈ 0` 会让人得出"瓶颈在应用侧"的错误结论 —— 那个结论只在没人看的时候成立。

| 段 | 证据 | 判定 |
| :-- | :-- | :-: |
| 应用侧 | 播放器自报 23.976fps drop=0；客户端一连上，播放器 CPU 反而从 16.0% **掉到** 5.2%（被饿着） | 不是瓶颈 |
| **Xvnc 比较+编码** | 有客户端时 Xvnc **73~81% 单核顶死**；二进制里只有 `InputThread`、无编码线程池 ⇒ 单核天花板；`CompareFB` 把变化区切成 **3757 矩形/秒**（≈1100 矩形/更新），每个小矩形单独走一遍编码 | **★瓶颈** |
| 传输 | 环回 Raw 零压缩 186 MB/s 照样 23.57fps ⇒ **带宽免费，压缩率不重要、压缩耗时才重要** | 不是瓶颈 |

A/B（视频窗固定 1920×1080，3 轮交替 ±0.06fps，另 4 次独立复现）：

| 服务端 `-CompareFB` | 客户端编码 | 送达 fps | 延迟 p50 | Xvnc CPU |
| :-: | :-- | :-: | :-: | :-: |
| 2（默认） | ZRLE 32bpp | 2.06 | 406ms | 79.1% |
| 2 | Tight q6 | 4.09 | 143ms | 67.6% |
| 0 | ZRLE | 3.32 | 383ms | 92.6% |
| **0** | **Tight q6** | **23.94（满帧 0 丢帧）** | **42ms** | 64.9% |

**11.6 倍。** 两边都要改——只把服务端调成 `-CompareFB 0` 而客户端仍用 ZRLE，只有 2.06 → 6.74fps，仍然卡。

> [!NOTE]
> `-CompareFB 1` 比默认的 `2` 还差，不要用。
> 代价实测：静止桌面与暂停视频下 `CompareFB` 0 与 2 **完全一样**（都是 0 更新、0% CPU）；最坏的滚动文本 Xvnc CPU +7pp（3%→10%）、流量 0.10→0.31 MB/s、延迟不变。
> 客户端其余设置：色深留全彩（`CompareFB 0` 下 32bpp 已满帧）、JPEG 质量留中档（q9 反而略慢且流量 5 倍）、压缩级别调低、缩放在客户端做。

还有一条反直觉的：**呈现路径不影响 VNC 送达帧率**。`CompareFB 0` + Tight 下，`--vo=gpu`（kgsl DRI3）23.94 / `gpu-next` 23.57 / `zink` 22.96 / `--vo=x11` 23.99 —— 全是满帧，差别只在应用自身 CPU（x11 路径是 GPU 路径的 3 倍）。所以呈现路径按**功耗**选，不要为了"流畅度"去改它。

---

## Electron 应用的界面闪黑块：`backdrop-filter` 的渲染面

一个 Electron 应用（Chromium 144）在切换页面时侧栏反复闪黑块。六组渲染后端对照（kgsl / llvmpipe / zink+Turnip / SwiftShader / 关 GPU 合成 / 全关 GPU）**全部复现**，只是频率不同 —— 这就排除了驱动层和 X 呈现层。

真凶是 **Chromium 合成器为 `backdrop-filter: blur(8px)` 建的「非根渲染面」**：那个面整块没画，露出背后的背景色。而那个元素的背景本来就不透明，**这个 blur 视觉上 100% 无用**。注入 CSS 去掉它：黑块 69 → 0，两个显示端各 20 次来回切换后都是 0 事件。

> [!TIP]
> 先查技术栈再动手。这个应用一眼看像 Qt（国产商店常见），实际 `ldd` 里没有任何 `libQt5*/libQt6*`，strings 里是 `Electron/40.8.0 + Chrome/144`。如果照着 Qt 的思路去试 `QT_QUICK_BACKEND=software` 之类，全是无效动作。

---

## 测量纪律

这些结论之所以能互相咬合，靠的是几条纪律。它们看着像小事，但本项目有多个结论曾互相打对台，根子都在这里。方法论参考了 [zalexdev/linux-um-arm64](https://github.com/zalexdev/linux-um-arm64) 的 harness。

- **跨 display 比较必须归一化到像素。** 本机 `:1` 是 2504×1152（288 万像素），`:2` 是 1280×1024（131 万像素），**差 2.2 倍**。直接比帧率就带着 2.2 倍的系统性偏差。
- **性能测量要带 `compute` 验证器。** 同一轮里跑一段纯用户态算术（不进内核）作对照：跨条件差异 >5% 或组内抖动 >8%，**整张表作废、什么都不打印**。相同指令流不可能有差异，有差异就是机器动了。实测并发跑多个测试时抖动会到 8.5%~40%。
- **条件交错跑，不分块跑；取中位数不取均值。** 分块跑会把温度漂移整个压在后半段条件上。
- **判据必须能区分"功能不存在"与"工具表达不了这个测试"。** 这条最值钱。反例：`pgrep -x claude` 不管 Claude 在不在跑都返回 0（进程 comm 是 `claude-real`、exe 是版本号路径），于是那道守卫形同不存在。同理，按 cmdline 文本匹配进程会把"命令行里恰好提到该程序名"的自己误判进去 —— 正确做法是 `readlink /proc/<pid>/exe`。
  > 还有个更阴的：某次测试在缺窗口管理器的 display 上跑，"最大化"成了空操作 → 窗口挂在屏幕外 → 抓帧器拒绝抓 → 帧数 0 → **表格全 0 看起来像"已修好"**。

`tools/measure-lib.sh` 把这几条做成了可直接 `source` 的函数。

---

## 已知问题

以下区分历史复验结果与仍需验证的部分，不代表所有应用、素材及 Android 前后台切换场景均已覆盖。

| 问题 | 状态 |
| :-- | :-- |
| 播放器黑帧 | 上文列出的呈现路径调整在历史 6 组 × 320 帧测试中均为 0 事件；其他素材及 Android surface 重建场景仍需单独复验，不能据此判定所有黑屏已解决。 |
| Chrome 148 硬件路径 | 该构建此前受 DRM render node 的 `EACCES` 阻挡，仍未验证恢复；OpenBot Chromium 156 显式 KGSL 路径已单独验证。 |
| VNC 侧 Vulkan swapchain | 已有补丁的历史测试慢 3.4 倍，当前配方使用 `MESA_VK_WSI_DEBUG=sw`。 |

---

## 致谢

- [**lfdevs/mesa-for-android-container**](https://github.com/lfdevs/mesa-for-android-container) —— Android 容器可用的 Mesa 构建，本项目的 GPU 地基。本仓 README 的组织方式也参考了它。
- [**termux/termux-x11**](https://github.com/termux/termux-x11) —— `:2` 显示服务。
- [**TigerVNC**](https://github.com/TigerVNC/tigervnc) —— `:1` 显示服务。
- **xMeM**、**Robert Kirkman**、**Lucas Fryzek**、**Rob Clark** 以及 Termux 维护团队 —— Freedreno KGSL 后端与相关移植工作。

---

## 许可

脚本与文档以 MIT 发布。第三方组件（Mesa、TigerVNC、Termux:X11 等）各自遵循其原始许可。

## 各脚本文件详细用法

本节把仓里每个脚本、每个 shim、每个诊断工具的作用、调用时机、依赖项、注意事项一次性讲完。

### 一、显示与 GPU 基础环境（files/desktop-env/）

#### gpu.sh —— GPU 环境变量（必先 source）

**作用**：设置 Vulkan ICD 为 freedreno/Turnip、`vblank_mode=0`（避免 GL 路径锁在刷新率上，glmark2-es2 从 119 分跃升到 1750 分）。**不**全局导出 `MESA_LOADER_DRIVER_OVERRIDE=kgsl`，因为 `--legacy`/`--soft` Xvnc 路线需要没有 kgsl；kgsl 由 `startvnc`/`:1`、`startx11`/`:2`、`display.sh` 分 display 单独开。

**调用**：每个新 shell 首先 source：
```bash
source files/desktop-env/gpu.sh
```

**注意**：`GPU_OFF=1` 或 `LIBGL_ALWAYS_SOFTWARE=1` 会强制软件渲染并提前 return。

#### electron-gpu.sh —— Electron 按 Chromium 版本自动分档

**作用**：读应用自带二进制的 Chrome 大版本（按 `路径|大小|mtime` 的 md5 缓存到 `~/.cache/electron-gpu`，二进制一换 key 自然失效），自动选档：
  - `≤144` → `kgsl`：不传 `--use-gl`，只加 `--ignore-gpu-blocklist`，配合 fakepci 吃真硬件。
  - `≥145` → `swsafe`：保守自动档；加 `--enable-unsafe-swiftshader`（Chrome ≥125 硬要求），允许硬件初始化失败时回退 SwiftShader，不强制软件渲染。
  - 识别不出版本 → `safe`：不传 `--use-gl`，加 `--ignore-gpu-blocklist`，兜底。
  另外可手动选 `off`（无 GPU 无光栅化）、`full`（激进光栅化/零拷贝，慎用，148 代 `--gpu-testing-*` 会起不来）、`egl`（仅排障，有害）。

**调用**：由 `electron-wrap` source，**不要直接执行**（它只导出 `ELECTRON_GPU_FLAGS`，不 `exec` 应用）。

**环境变量**：
  - `ELECTRON_GPU=off|software|safe|full|egl`：手动覆盖自动分档。
  - `ELECTRON_FAKEPCI=0`：单独关掉 PCI 伪造 shim。
  - `ELECTRON_SCALE`：显式设备缩放因子，优先于自动探测；`UI_FIT_DISABLE=1` 恢复 1.5 默认。
  - `DISPLAY=:1`/`:2`：决定 kgsl 原生路径（两侧都走 kgsl，`:1` 因 zink CreateSwapchainKHR 失败不能走 zink）。

#### display.sh —— 显示目标自动选择（:1 VNC vs :2 Termux:X11）

**作用**：`DISPLAY` 为空或 `:0` 时，自动挑一个活着的 display。`:1` 判 socket `/tmp/.X11-unix/X1` 存在且 `/root/.vnc/localhost:1.pid` 里的进程还活着（socket 可能残留）；`:2` 判 socket 存在（宿主 Android App 内 X server，容器内 /proc 看不到，socket 是唯一信号）。两个都活着时，若 `DISPLAY_AUTO=1` 且 `/root/工具箱/sh/xidle` 可执行，按 XScreenSaver 空闲毫秒选谁小用谁；否则回退 `:1` 优先。零 fork，不扫 `/proc`。

**调用**：
```bash
source files/desktop-env/display.sh
echo $DISPLAY   # :1 或 :2
```

#### cursor-sync.sh —— 光标主题与大小同步到 X 层

**作用**：读 xfconf `/Gtk/CursorThemeName`、`/Gtk/CursorThemeSize`（D-Bus 总线从该 display 上的 xfsettingsd  environ 借），merge 到 xrdb `Xcursor.theme/size/theme_core`，再 `xsetroot -cursor_name left_ptr` 重设根窗光标。**只读 xfconf，不设 `XCURSOR_*` 环境变量**，GUI 始终是唯一真源。兜底链：xfconf → xrdb 现值 → 保守默认 Adwaita/48，失败会明确说出来而非静默。

**调用**：
```bash
files/desktop-env/cursor-sync.sh        # 用当前 $DISPLAY
files/desktop-env/cursor-sync.sh :1 :2   # 指定多个 display
```

**注意**：已打开的窗口在创建时就定好了光标，不会立刻变；根窗/桌面立刻生效，其余应用重开即可。会话启动时由 `startx11(:2)` / `~/.vnc/xstartup(:1)` 调用，也可随时手动跑一次立即生效。

#### im.sh —— 中文输入法环境（ibus + libpinyin）

**作用**：导出 `GTK_IM_MODULE=ibus`、`QT_IM_MODULE=ibus`、`XMODIFIERS=@im=ibus`、`QT4_IM_MODULE=ibus`、`CLUTTER_IM_MODULE=ibus`。选 ibus 而非 fcitx5，因为 ibus 框架已装，只缺引擎（装 ibus-libpinyin 仅新增 6 个包），fcitx5 全家桶要新装 75 个包。首次用可能要先跑 `ibus-setup` 添加“智能拼音”，切换快捷键默认 Ctrl+Space。

**调用**：在 `startx11(:2)` / `~/.vnc/xstartup(:1)` 起桌面前 source；也可在交互 shell 手动 source。

#### exit.sh —— 退出清理（可选，交互 shell）

**作用**：覆盖内建 `exit`，在离开前杀掉 `/tmp/xfce.pid` 记录的 XFCE 进程树、`Xtigervnc`、`termux.x11`，避免 exit 卡住或留下僵尸显示服务。只在交互 shell 生效，不影响 claude wrapper 子进程。

**调用**：
```bash
source files/desktop-env/exit.sh
exit   # 触发清理后离开
```

#### apps.sh —— 各应用运行时环境

**作用**：`LANG=zh_CN.UTF-8`、`LANGUAGE=zh_CN.UTF-8`、`XDG_RUNTIME_DIR=/tmp/runtime-root`、`QT_QPA_PLATFORM=xcb`、`QT_AUTO_SCREEN_SCALE_FACTOR=1`、`TMPDIR=/tmp`、`PULSE_SERVER=127.0.0.1`；VLC 插件路径；DBUS 系统总线（socket 存在才设）；Electron/Firefox 关沙箱、关游戏手柄/HID；`SHELL` 修成 `/etc/shells` 里的绝对路径（避免 pkexec rc=127）。

**调用**：`~/.bashrc` 登录 shell 时 source，新桌面会话生效。

### 二、Electron 启动（files/local-lib/electron-shim/）

#### fakepci.c / fakepci.so —— PCI 枚举伪造 shim（Electron GPU 的决定性开关）

**作用**：`LD_PRELOAD` 拦截 `fopen`/`fopen64`/`open`/`open64`，把对 `/proc/bus/pci/devices` 的访问重定向到 `$FAKE_PCI_FILE` 指向的普通文件（内容是内核 `drivers/pci/proc.c` 的 `show_device` 格式，本机是一条 `msm` Adreno 条目）。其余路径原样透传。只在被 `LD_PRELOAD` 时生效，对系统零影响。

**原因**：proot 容器里 `/proc/bus/pci/devices` 被 SELinux 拦（EACCES，不是 ENOENT），Chromium GPU 进程枚举 PCI 为空就直接判“无 GPU”，`exit_code=256` 循环重启，应用最终退出。挂上 fakepci 后 GPU 进程会持有 2~3 个 `/dev/kgsl-3d0` fd（真硬件）。

**安装**：
```bash
mkdir -p /root/.local/lib/electron-shim
cp files/local-lib/electron-shim/fakepci.so files/local-lib/electron-shim/fake-pci-devices /root/.local/lib/electron-shim/
```

**重新编译**：
```bash
gcc -shared -fPIC -o /root/.local/lib/electron-shim/fakepci.so files/local-lib/electron-shim/fakepci.c
```

**aarch64 注意**：`fakepci.c` **务必 `#include <stdlib.h>`**。少了它，`getenv` 被当成返回 `int` 的隐式声明，64 位指针截成 32 位，读到的环境变量是乱码，只在 arm64 上复现。

#### electron-wrap —— 通用 Electron 启动包装

**作用**：proot 假 root 下 Electron 必须 `--no-sandbox`（chrome-sandbox 需 setuid root，假 root 位不生效，裸跑报 "Running as root without --no-sandbox is not supported"）和 `--disable-dev-shm-usage`（`/dev/shm` 被 `start.sh` 绑成了 `/root`）。`BIN` 必须在 source `electron-gpu.sh` **之前**取到，以便按二进制 Chrome 版本自动分档。幂等注入：传进来的参数里已含 `--no-sandbox`/`--disable-dev-shm-usage` 则不重复加。有 `ELECTRON_GPU_FLAGS` 就用它那套，否则退回最小注入。

**前提**：`/root/.config/desktop-env/gpu.sh` 和 `electron-gpu.sh` 必须存在（该脚本读的固定路径）。仓里的真实文件在 `files/desktop-env/`，需先拷贝或软链过去。

**调用**：
```bash
# 前置：把 configs 装到固定路径
mkdir -p /root/.config/desktop-env
ln -sf /home/delms/gpu-desktop-for-android-container/files/desktop-env/gpu.sh /root/.config/desktop-env/gpu.sh
ln -sf /home/delms/gpu-desktop-for-android-container/files/desktop-env/electron-gpu.sh /root/.config/desktop-env/electron-gpu.sh
# 启动
export DISPLAY=:0
export LD_PRELOAD=/root/.local/lib/electron-shim/fakepci.so
export FAKE_PCI_FILE=/root/.local/lib/electron-shim/fake-pci-devices
files/local-lib/electron-shim/electron-wrap /path/to/electron/app
```

### 三、视频播放呈现策略（tools/）

#### present-policy.sh —— 安全上屏策略（只定义函数，source 不改当前环境）

**作用**：解决 GL/EGL+x11egl+kgsl 原生 DRI3 路径下 20%~30% 帧整窗全黑（无 `xshmfence` 围栏，X 服务端拷半成品 dmabuf）。三种绕法，按开销从省到贵：
  ① 应用有纯 X 输出开关 → `vlc --vout=xcb_x11`；
  ② 应用有 Vulkan 输出开关 → `mpv --vo=gpu-next --gpu-api=vulkan --gpu-context=x11vk`；
  ③ 应用只有 GL（没开关）→ `MESA_LOADER_DRIVER_OVERRIDE=zink`（GL→Vulkan→Turnip，present 走带围栏的 Vulkan WSI，只需 1 个环境变量）。
  `:1` VNC 侧 Xtivnc-dri3 没注册 fd-fence 后端，Vulkan 原生 present 直接失败，必须 `MESA_VK_WSI_DEBUG=sw`（改走 MIT-SHM）。`:2` Termux:X11 有 fd-fence，不需要 sw。

**函数**：`present_policy_disp`、`present_policy_server`、`present_policy_env`、`present_policy_gl_safe`、`present_policy_args <mpv|vlc>`。

#### present-run.sh —— 通用“安全上屏”启动器

**作用**：先套 `present-policy.sh` 的绕法③（zink，必要时 `MESA_VK_WSI_DEBUG=sw`），再 `exec` 后面的命令。给只会用 OpenGL、又没有输出后端开关的程序用。实测 0 闪烁。

**调用**：
```bash
tools/present-run <命令> [参数...]
PRESENT_POLICY=0 tools/present-run <命令>   # 等于直接跑该命令，跳过策略
```
也可直接写进 `.desktop` 的 `Exec=`，例如 `Exec=present-run kylin-video-new %U`。

#### mpv-wrap.sh —— mpv 默认输出包装

**作用**：`~/.local/bin/mpv` → 本文件，固定执行 `/usr/bin/mpv`，避免 PATH 递归。`:1`/`:2` 默认用 `xcb_x11` 输出（避开 GL 黑帧）；显式 `--vo`/`-V`/`--no-video`/`--gpu-*`/`--vulkan-*`/`--opengl-*`/配置相关参数会关闭自动选择，原样透传。非视频/查询/编码任务原样透传，不修改全局 GPU 环境。`MPV_VO_AUTO=0` 关闭自动选择。

**调用**：`ln -sf tools/mpv-wrap.sh ~/.local/bin/mpv`，然后正常用 `mpv`。

#### vlc-wrap.sh —— VLC 顶层包装

**作用**：`:1`(VNC)与`:2`(Termux:X11)默认用 `xcb_x11` 输出（GL 输出有重复帧，实测 xcb_x11 通过视频验收）。`VLC_VOUT_AUTO=0` 关闭自动选择；显式 `--vout`/`-V`/`-V?*`/`--no-video` 优先，`--` 后全是媒体参数。内层本体在 `/root/.local/lib/vlc-shim/vlc-core.sh`，**绝不能再指向 `/usr/local/bin/vlc`**（那是本文件自身，会无限递归）。

**调用**：`ln -sf tools/vlc-wrap.sh ~/.local/bin/vlc`（和 `/usr/local/bin/vlc`），然后正常用 `vlc`。

### 四、诊断与测试（tools/）

#### probe-all.sh —— 本地并发诊断（不消耗 API，只读）

**作用**：跑多个独立探针，每个输出写到 `/tmp/probe-out/<名字>.txt`，最后统一汇总。全部只读，不改任何文件，不装任何东西；并发跑但有 `MAXJOBS=6` 上限，避免拖死手机；不做全盘 `find`，一律 `bounded -maxdepth`；`pkill`/`pgrep` 一律用方括号写法防止匹配到自己 shell。

**探针**：`gl_paths vk_present displays apps_entry overlay_shims locale_l10n spark_store linglong services vnc_state electron_hooks aria2 disk_pkg`。

**调用**：
```bash
tools/probe-all.sh --list   # 列出所有探针
tools/probe-all.sh          # 跑全部
tools/probe-all.sh gl_paths # 只跑某一个
```

#### regression-test.sh —— 应用全面回归测试

**作用**：回答四个问题，在 `:1`(VNC) 和 `:2`(Termux:X11) 两套显示上分别验：
  ① 能不能打开（启动后存活 + 是否真有窗口）；
  ② 有没有走 GPU（进程 fd 里是否有 `/dev/kgsl-3d0`，比 glxinfo 更硬）；
  ③ 汉化到不到位（`.desktop` 有无 `Name[zh_CN]` + 有无 zh_CN `.mo/.qm`）；
  ④ 防不防更新覆盖（入口是否走用户级 override 或 `/usr/local/bin` 包装）。

**调用**：
```bash
tools/regression-test.sh           # 全量，两个 display 都测
tools/regression-test.sh :1        # 只测 :1
tools/regression-test.sh :1 vlc    # 只测 :1 上的 vlc
tools/regression-test.sh --static  # 只做静态检查，不启动应用（快）
tools/regression-test.sh --list    # 列出会测哪些应用
WAIT=6 tools/regression-test.sh    # 每个应用等几秒再判定
```

**设计**：每个应用启动 `${WAIT}` 秒后判定，然后按 PID 精确杀进程组（不用 `pkill -f`，避免自杀 exit 144）。结果写 `/tmp/regression/`。

#### app-launch-test.sh —— 所有 .desktop 启动实测

**作用**：逐个 `/usr/share/applications/*.desktop` 启动，等 `$WAIT` 秒，判断进程能否存活（存活 = 能打开；秒退/崩溃 = 打不开）。跳过会话/关机/锁屏类（会真的把桌面关掉）和 xfce 自带视频（用户说不修）。

**调用**：
```bash
WAIT=6 tools/app-launch-test.sh
# 报告在 /tmp/app_launch_report.txt，每行 OK / MISS / SKIP
```

#### xwdjudge.py —— xwd 黑块/纯色判定（无 PIL 依赖）

**作用**：直接解析 xwd ZPixmap 数据，判据：有画面 = 唯一色数 > 500 且 最多色占比 < 92%。按 8x8 网格统计每块唯一色数与均值亮度，区分整屏黑/纯色、局部黑块。

**调用**：
```bash
# 先抓一帧：xwd -root -display :1 > /tmp/frame.xwd
tools/xwdjudge.py /tmp/frame.xwd [标签]
```

#### xwd2png.py —— xwd → PNG（无 PIL/convert）

**作用**：本机没 PIL 也没 ImageMagick，纯标准库把 xwd 转 PNG，可选缩放倍数分母（默认 2）。

**调用**：
```bash
tools/xwd2png.py in.xwd out.png [分母]
```

#### measure-lib.sh —— 测量纪律工具库

**作用**：source 后提供归一化、验证器、交错采样、中位数等测量函数，避免“分块跑、无验证器、均值被降频尖峰拽走”的问题。

**函数**：`m_display_px <display>`、`m_norm <数值> <display>`、`m_compute_sample`、`m_validate_init/add/verdict`、`m_interleave "<命令>" <轮数> <函数>`、`m_median <数...>`、`m_self_check_hint`。

**调用**：
```bash
source tools/measure-lib.sh
m_display_px :1
```

### 五、宿主侧清理（tools/）

#### termux-clean.sh —— Termux 侧垃圾清理（默认预览）

**作用**：在 Termux 侧运行，默认只预览（dry-run），加 `--apply` 才真删。永不触碰：`~/Ubuntu`（proot 根）、`~/.config/gpt_claude_ai`（密钥）、`~/storage`、`~/start.sh`。清理 apt 包缓存、`usr/tmp` 临时文件（跳过 proot-*/codex-* 运行时文件、`battery.json`、`pulse-*`、`.X11-unix`、`.X*`）、用户缓存等。`find` 结果 NUL 分隔，路径带空格/通配符不拆。

**调用**：
```bash
tools/termux-clean.sh          # 预览，不删除
tools/termux-clean.sh --apply  # 真正删除
```

## 完整启动顺序（新会话）

```bash
# 0. fakepci shim（只需一次）
★先 unset，避免上次残留的 LD_PRELOAD 让 cp/python3 等非 Electron 二进制 segfault：
unset LD_PRELOAD FAKE_PCI_FILE 2>/dev/null || true
must run from repo root:
cd /home/delms/gpu-desktop-for-android-container
mkdir -p /root/.local/lib/electron-shim
cp files/local-lib/electron-shim/fakepci.so files/local-lib/electron-shim/fake-pci-devices /root/.local/lib/electron-shim/

# 1. 基础环境
export DISPLAY=:0
source files/desktop-env/gpu.sh
source files/desktop-env/display.sh
source files/desktop-env/im.sh
source files/desktop-env/apps.sh

# 2. 光标（可选）
python3 tools/make-hidpi-cursor.py Adwaita Adwaita-hidpi 24,32,48,64,96,128
files/desktop-env/cursor-sync.sh :1 :2

# 3. 启动 OpenBot（包装器只给 Electron 进程加载 fakepci）
ELECTRON_SCALE=1 OPENBOT_DISABLE_GPU=0 ELECTRON_GPU=kgsl \
MESA_LOADER_DRIVER_OVERRIDE=kgsl EGL_PLATFORM=x11 LIBGL_ALWAYS_SOFTWARE=0 \
/root/.local/lib/electron-shim/electron-wrap \
/home/delms/openbot/dist/linux-arm64-unpacked/openbot --password-store=gnome-libsecret
```

**非致命噪声（可忽略）**：`dbus` 连不上系统总线 `/run/dbus/system_bus_socket`、keyring/登录相关警告，不影响应用启动。系统总线仍未由本仓启动；这不影响 `openbot://` 的 XDG 协议关联。

**风险点**：`electron-wrap`、`mpv-wrap`、`vlc-wrap`、`present-run` 依赖的 symlink 和内层二进制（`~/.local/bin/`、`/root/.local/lib/` 下）需手动建好才能用；`:0`/`:1`/`:2` 必须有一个活着的 X 服务（`/tmp/.X11-unix/X< n >` 存在），否则窗口无处落地，进程秒退。

