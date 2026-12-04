#!/bin/bash
# ══════════════════════════════════════════════════════════════════════════════
# desktop-env/electron-gpu.sh —— Electron/Chromium 专用 GPU 环境 (2026-09-24)
#
# 为什么 Electron 要单独一套(不能和 Firefox/VLC 共用 gpu.sh):
#   · Chromium 的 GPU 初始化【不看】环境变量里的 Mesa 设置, 它有自己的一套命令行开关,
#     且会先做设备枚举(PCI / /sys/class/drm) 再决定用不用 GPU。
#   · 本机 PCI 枚举拿不到 → 日志必现 `pcilib: Cannot open /proc/bus/pci/devices`。
#     ★2026-09-24 已攻克这一条(见 已验证事实 E-AY): /proc/bus/pci 目录其实【存在】, devices 文件是
#       EACCES(SELinux 拦)而非 ENOENT → LD_PRELOAD 劫持 open/fopen 把它重定向到一个伪造文件即可,
#       GPU 子进程会继承这个 LD_PRELOAD。实测 GPU 进程随即持有 3 个 /dev/kgsl-3d0 fd(真硬件)。
#   · 所以 Electron 仍需【命令行参数】而不是【Mesa 环境变量】来调 GPU, 两套机制必须分开管。
#
# 用法: 由 electron-wrap 在启动前 source, 然后用 $ELECTRON_GPU_FLAGS 展开到命令行。
#   . /root/.config/desktop-env/electron-gpu.sh
#   exec "$BIN" $ELECTRON_GPU_FLAGS "$@"
#
# 逃生开关:
#   GPU_OFF=1 / LIBGL_ALWAYS_SOFTWARE=1 → 禁用GPU，保留CPU软件绘制；优先于硬件档
#   ELECTRON_GPU=off   → 禁用GPU及软件GL光栅器(原有排障档)
#   ELECTRON_GPU=safe  → 默认: 伪造 PCI + 走默认 egl-angle(实测能吃到 kgsl)
#   ELECTRON_GPU=kgsl  → 显式请求硬件档；新 Chromium 需按应用实测
#   ELECTRON_GPU=full  → safe 再加激进参数(光栅化/零拷贝等)
#   ELECTRON_FAKEPCI=0 → 单独关掉 PCI 伪造(排障用; 关掉后必然回到软件光栅)
# ══════════════════════════════════════════════════════════════════════════════

# ── 基础: proot 假 root 下 Electron 必需的两个, 与 GPU 无关但不能少 ──
#   --no-sandbox            chrome-sandbox 要 setuid root, proot 假 root 位不生效
#   --disable-dev-shm-usage 本环境 /dev/shm 被 start.sh 绑成了 /root
_EL_BASE="--no-sandbox --disable-dev-shm-usage --disable-gpu-sandbox"

# 显式软件请求优先，不让显示默认值或硬件档重新打开GPU。
_EL_SOFTWARE=0
case "${LIBGL_ALWAYS_SOFTWARE:-0}" in
  1|true|TRUE|yes|YES|on|ON) _EL_SOFTWARE=1 ;;
esac
case "${MESA_LOADER_DRIVER_OVERRIDE:-}:${GALLIUM_DRIVER:-}" in
  swrast:*|llvmpipe:*|softpipe:*|*:llvmpipe|*:softpipe) _EL_SOFTWARE=1 ;;
esac
[ "${GPU_OFF:-0}" = 1 ] && _EL_SOFTWARE=1
case "${ELECTRON_GPU:-}" in off|software) _EL_SOFTWARE=1 ;; esac
for _el_arg in "$@"; do
  [ "$_el_arg" = -- ] && break
  [ "$_el_arg" = --disable-gpu ] && _EL_SOFTWARE=1
done
unset _el_arg

# ── 按 display 分流: :1(TigerVNC+DRI3补丁) 与 :2(Termux:X11) 的呈现路径不同 ──
_d="${DISPLAY:-:1}"
case "$_d" in
  :1|:1.*)
    # VNC 侧: Xtigervnc-dri3 走 lorie DRI3-over-mmap。
    # ★实测: zink 在 :1 上会 CreateSwapchainKHR 失败(VK_ERROR_INITIALIZATION_FAILED),
    #   所以这里和其它应用一样必须走 kgsl 原生, 不能让它落到 zink。
    _EL_DISP_ENV="MESA_LOADER_DRIVER_OVERRIDE=kgsl EGL_PLATFORM=x11 LIBGL_ALWAYS_SOFTWARE=0"
    ;;
  :2|:2.*)
    # Termux:X11 侧: 原生 DRI3 + Present, 还有 AHardwareBuffer 零拷贝通道, 天花板更高。
    _EL_DISP_ENV="MESA_LOADER_DRIVER_OVERRIDE=kgsl EGL_PLATFORM=x11 LIBGL_ALWAYS_SOFTWARE=0"
    ;;
  *)
    _EL_DISP_ENV=""
    ;;
esac

# ── ★PCI 伪造(2026-09-24, E-AY): Chromium 吃到 kgsl 的【决定性开关】──
#   GPU 子进程死在 `pcilib: Cannot open /proc/bus/pci/devices`(EACCES), 连 EGL 都没初始化就 exit 1。
#   劫持后才暴露出第二层错误(--use-gl=egl 被拒), 去掉 --use-gl 才真正走到 `Using DRI3 for screen 0`。
#   实测对照(同命令同 DISPLAY): 挂 fakepci → GPU 进程 kgsl fd=3; 不挂 → 0。
#   本体在 /root/.local/lib/electron-shim(用户级, 与 spark-shim 同级; 不归 dpkg 管, apt 与应用自更新都冲不掉);
#   只劫持这一个路径, 其余原样透传。
#   ★LD_PRELOAD 用【追加】不用覆盖 —— VLC 等应用也在用 LD_PRELOAD shim, 别互相顶掉。
_EL_SHIM=/root/.local/lib/electron-shim
if [ "$_EL_SOFTWARE" = 1 ]; then
  # 重复source时仅移除本策略的fakepci，保留调用方的其它preload。
  _el_preloads=(); _el_kept=()
  IFS=': ' read -r -a _el_preloads <<< "${LD_PRELOAD:-}"
  for _el_lib in "${_el_preloads[@]}"; do
    [ "$_el_lib" = "$_EL_SHIM/fakepci.so" ] || _el_kept+=("$_el_lib")
  done
  if [ "${#_el_kept[@]}" -gt 0 ]; then
    printf -v LD_PRELOAD '%s:' "${_el_kept[@]}"
    export LD_PRELOAD="${LD_PRELOAD%:}"
  else
    unset LD_PRELOAD
  fi
  [ "${FAKE_PCI_FILE:-}" = "$_EL_SHIM/fake-pci-devices" ] && unset FAKE_PCI_FILE
  unset _el_preloads _el_kept _el_lib
elif [ "${ELECTRON_FAKEPCI:-1}" = 1 ] && [ -f "$_EL_SHIM/fakepci.so" ] && [ -f "$_EL_SHIM/fake-pci-devices" ]; then
  case ":${LD_PRELOAD:-}:" in
    *":$_EL_SHIM/fakepci.so:"*) : ;;                      # 已挂: 幂等
    *) export LD_PRELOAD="$_EL_SHIM/fakepci.so${LD_PRELOAD:+:$LD_PRELOAD}" ;;
  esac
  export FAKE_PCI_FILE="$_EL_SHIM/fake-pci-devices"
fi

# ── ★版本探测(2026-09-24, E-BF/E-BH): 不同 Chrome 代的要求【正好相反】, 必须按版本分流 ──
#   144 及更早: fopen /proc/bus/pci/devices 成功后【直接 open /dev/kgsl-3d0】→ fakepci 就能吃硬件。
#   Chromium 148 旧测试: 需要 DRM render node fd, 本机 /dev/dri/renderD128 返回 EACCES,
#               所以自动档采用软件回退。
#   OpenBot Chromium 156 后续显式选 ELECTRON_GPU=kgsl 已验证可用；版本自动档是保守默认，
#   不能据此断言所有较新 Chromium 都无法走 KGSL。
#   Chrome ≥125 的 SwiftShader 回退必须显式加 --enable-unsafe-swiftshader，
#   否则 GPU 进程静默 exit 1。
#   ★调用方(包装脚本)需在 source 本文件【之前】定义 BIN 或 ELECTRON_BIN 指向真实可执行文件;
#     拿不到就退回保守档, 绝不让应用起不来。
#   ★缓存: 二进制动辄 200MB, 每次启动 strings 一遍会明显拖慢; 按 路径|device|inode|size|纳秒mtime|纳秒ctime 做 key 缓存,
#     二进制一换(升级/替换)key 自然失效, 无需手动清。
_EL_CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/electron-gpu"
_el_chrome_major() {   # $1=可执行文件 → 打印 major; 拿不到就打印空
  [ -n "${1:-}" ] && [ -r "$1" ] || return 0
  local st key f v
  st=$(stat -Lc '%d|%i|%s|%y|%z' "$1" 2>/dev/null) || return 0
  key=$(printf '%s|%s' "$1" "$st" | md5sum 2>/dev/null | cut -d' ' -f1)
  [ -n "$key" ] || return 0
  f="$_EL_CACHE/$key"
  if [ -r "$f" ]; then cat "$f" 2>/dev/null; return 0; fi
  v=$(strings "$1" 2>/dev/null | grep -oE 'Chrome/[0-9]+' | sort -u | head -1 | cut -d/ -f2)
  mkdir -p "$_EL_CACHE" 2>/dev/null && printf '%s' "$v" > "$f" 2>/dev/null
  printf '%s' "$v"
}
_EL_MAJOR=$(_el_chrome_major "${ELECTRON_BIN:-${BIN:-}}")

# 自动选档(显式设的 ELECTRON_GPU 优先, 见下面的 :-)
#   自动档: ≤144 → kgsl; ≥145 → swsafe; 探测不到 → safe。
#   这是保守默认值，不是硬件上限；OpenBot Chromium 156 显式选 kgsl 已验证可用。
if [ -n "$_EL_MAJOR" ] 2>/dev/null; then
  if [ "$_EL_MAJOR" -le 144 ] 2>/dev/null; then _EL_AUTO=kgsl; else _EL_AUTO=swsafe; fi
else
  _EL_AUTO=safe
fi

# ── GPU 参数分级 ──
_EL_MODE="${ELECTRON_GPU:-$_EL_AUTO}"
if [ "$_EL_SOFTWARE" = 1 ] && [ "$_EL_MODE" != off ]; then _EL_MODE=software; fi
case "$_EL_MODE" in
  software)
    ELECTRON_GPU_FLAGS="$_EL_BASE --disable-gpu"
    ;;
  off)
    ELECTRON_GPU_FLAGS="$_EL_BASE --disable-gpu --disable-software-rasterizer"
    ;;
  kgsl)
    # ★真硬件档: 配合上面的 fakepci。自动档只给 ≤144 代；显式覆盖可测试更新版本。
    #   OpenBot Chromium 156 显式选 kgsl 后，GPU 进程持有 /dev/kgsl-3d0 fd，
    #   且持续运行超过两分钟无 GPU 崩溃。
    #   实测 144 代 GPU 进程持有 /dev/kgsl-3d0 fd(2~3 个),
    #   130 代由 CDP 证实 renderer=ANGLE(Mesa, zink … Adreno 830v1 MESA_TURNIP) 且三项 feature enabled。
    #   ★【绝对不要加 --use-gl】: Chrome 144 只接受 (gl=egl-angle, angle=default), 传 egl 会被
    #     gl_factory.cc 拒掉 → Exiting GPU process → 回落 SwiftShader。
    ELECTRON_GPU_FLAGS="$_EL_BASE --ignore-gpu-blocklist"
    ;;
  swsafe)
    # ★软件可用档(自动分给 ≥145 代): 适用于硬件初始化失败的 Chromium 构建。
    #   --enable-unsafe-swiftshader 是 Chrome ≥125 的硬要求, 不加则 GpuInit 静默失败 → 崩 3 次 → GL 全关。
    #   加了之后: 崩溃 0, WebGL/WebGPU/Canvas 从 disabled_off 变 unavailable_software(软件可用)。
    ELECTRON_GPU_FLAGS="$_EL_BASE --ignore-gpu-blocklist --enable-unsafe-swiftshader"
    ;;
  full)
    # 实验档: 在 kgsl 基础上加激进参数。★不含 --gpu-testing-*-id(那两个在 Chrome 148 上会让应用起不来)。
    ELECTRON_GPU_FLAGS="$_EL_BASE --ignore-gpu-blocklist \
--enable-gpu-rasterization --enable-zero-copy --disable-gpu-driver-bug-workarounds"
    ;;
  safe|*)
    # ★兜底档(探测不到版本时用)。★2026-09-24 重要修正: 这里【曾经】用 --use-gl=egl,
    #   实测证明那是【有害的】 —— Chrome 120 代加上它会从
    #     impl=(gl=egl-angle,angle=opengl) / renderer=ANGLE(Mesa, zink … Adreno 830v1)  [真硬件]
    #   变成
    #     impl=(gl=egl-angle,angle=swiftshader) / renderer=SwiftShader + GPU 崩溃 3 次  [软件]
    #   80~144 各代实测【都靠"不传 --use-gl"吃到硬件】; 而 148 代用这套虽然吃不到硬件, 但窗口正常、
    #   崩溃 0 —— 所以"不传 --use-gl + --ignore-gpu-blocklist"是对所有代都安全的兜底, 严格优于 --use-gl=egl。
    ELECTRON_GPU_FLAGS="$_EL_BASE --ignore-gpu-blocklist"
    ;;
  egl)
    # 仅留作排障对照(复现"加了 --use-gl=egl 反而掉到 SwiftShader"那个现象), 日常不要用。
    ELECTRON_GPU_FLAGS="$_EL_BASE --use-gl=egl"
    ;;
esac

# 把 display 相关的 Mesa 变量导出(对 Electron 自身影响有限, 但它内部起的
# 辅助进程/子进程若走 GL 仍会读到; 且与 gpu.sh 保持口径一致便于排障)
if [ "$_EL_SOFTWARE" = 1 ]; then
  export LIBGL_ALWAYS_SOFTWARE=1
  case "${MESA_LOADER_DRIVER_OVERRIDE:-}" in kgsl|zink) unset MESA_LOADER_DRIVER_OVERRIDE ;; esac
  case "${GALLIUM_DRIVER:-}" in kgsl|zink) unset GALLIUM_DRIVER ;; esac
elif [ -n "$_EL_DISP_ENV" ]; then
  # 这些是当前应用/显示的默认值；不覆盖调用方明确指定的驱动或平台。
  for _kv in $_EL_DISP_ENV; do
    _el_name="${_kv%%=*}"
    [ -v "$_el_name" ] || export "${_kv?}"
  done
fi
unset _d _kv _el_name _EL_DISP_ENV _EL_SOFTWARE _EL_MODE

# ── ★字体等比例放大(2026-09-28, 用户级; 所有走本文件的 Electron 应用统一生效) ──
#   Electron/Chromium【不认】系统字体 DPI(XFCE 的 Sans 24 / Xft.DPI 只对 GTK/Qt 生效),
#   只能用这个命令行开关在渲染层等比放大整个 UI(含字体)。放这里 = 落雪/星火/Bilibili 及
#   以后任何经 electron-wrap 或本 GPU 文件的 Electron 应用【一处统一放大】(方案3)。
#   默认每次启动按当前工作区计算（用户级 adaptive-ui/electron profile），兼顾横竖屏。
#   显式 ELECTRON_SCALE 始终优先；UI_FIT_DISABLE=1 恢复旧默认1.5。
#   仅局部变量承接结果，不 export 自动结果，避免子应用继承过时的屏幕比例。
_EL_SCALE="${ELECTRON_SCALE:-}"
if [ -z "$_EL_SCALE" ] && [ "${UI_FIT_DISABLE:-0}" != 1 ] && [ -x /root/.local/bin/ui-fit ] &&
   /root/.local/bin/ui-fit is-enabled --app electron --target "${ELECTRON_BIN:-${BIN:-}}"; then
  _EL_SCALE=$(/root/.local/bin/ui-fit --app electron --profile electron --factor 2>/dev/null) || _EL_SCALE=""
fi
_EL_SCALE="${_EL_SCALE:-1.5}"
case "$_EL_SCALE" in
  1|1.0|"") : ;;
  *) ELECTRON_GPU_FLAGS="$ELECTRON_GPU_FLAGS --force-device-scale-factor=$_EL_SCALE" ;;
esac
unset _EL_SCALE

export ELECTRON_GPU_FLAGS
