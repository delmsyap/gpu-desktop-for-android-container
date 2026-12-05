# Install lfdevs Mesa 27 on Ubuntu Questing ARM64

This guide installs **Mesa 27.0.0-devel-20261025-r2** inside Ubuntu 25.10
(`questing`) ARM64. It does not install or change anything on the Android host.
The release archive replaces distribution-owned Mesa files directly; it is not
a Debian package and APT does not track its contents.

The tested device uses Adreno 650. The installation provides KGSL OpenGL,
Freedreno/Turnip Vulkan, and Termux:VA support files. Installing the files does
not configure the Android-side Termux:VA service.

## Release and compatibility

Use the standard Mesa release, not the separate `turnip-` package:

| Item | Value |
| --- | --- |
| Release | [`mesa-27.0.0-devel-20261025-r2`](https://github.com/lfdevs/mesa-for-android-container/releases/tag/mesa-27.0.0-devel-20261025-r2) |
| Asset | `mesa-for-android-container_27.0.0-devel-20261025-r2_ubuntu_questing_arm64.tar.gz` |
| SHA-256 | `f0a18561df2ffb2a15a5a18f9c37d28263c7aaa61a28a4f67af52e1d32169f08` |
| Archive paths | 74 files and symlinks under `/usr` |

The asset matches Ubuntu Questing ARM64. Do not use it on Noble, Resolute,
Debian, or Termux's Android runtime. This is an upstream development build.
Its published checksum detects a damaged or mismatched download; it is not a
package signature.

## Before installation

1. Save work and close OpenBot, browsers, terminals using GL, and other GUI
   applications.
2. Log out of XFCE so processes release the Mesa libraries.
3. Open a root shell inside the Questing container. Do not run these commands
   in Termux or on Android.
4. Confirm the container release and architecture:

```bash
. /etc/os-release
printf 'distribution=%s version=%s codename=%s\n' "$ID" "$VERSION_ID" "$VERSION_CODENAME"
dpkg --print-architecture
id -u
```

Expected values are `ubuntu`, `25.10`, `questing`, `arm64`, and `0`.

Use persistent, disk-backed storage for the download and rollback files. Keep
them until the graphics checks pass. The commands below use `/root`; set
`work` to another persistent directory if `/root` is too small.

## Download and verify

Run as root inside Ubuntu:

```bash
set -eu
work=/root/mesa-27.0.0-devel-20261025-r2
archive=mesa-for-android-container_27.0.0-devel-20261025-r2_ubuntu_questing_arm64.tar.gz
backup="$work/backup"
stage="$work/stage"
mkdir -p "$work"
test ! -e "$backup"
curl --fail --location --retry 3 \
  "https://github.com/lfdevs/mesa-for-android-container/releases/download/mesa-27.0.0-devel-20261025-r2/$archive" \
  --output "$work/$archive"
printf '%s  %s\n' \
  f0a18561df2ffb2a15a5a18f9c37d28263c7aaa61a28a4f67af52e1d32169f08 \
  "$work/$archive" | sha256sum --check -
```

Stop if checksum verification fails. Do not reuse a backup directory from a
previous installation.

## Back up and install

The backup records each archive destination that already exists, including
symlinks, and stores those original files with their permissions. The staging
check rejects absolute paths, parent-directory traversal, and entries outside
`usr` before extraction.

```bash
set -eu
work=/root/mesa-27.0.0-devel-20261025-r2
archive=mesa-for-android-container_27.0.0-devel-20261025-r2_ubuntu_questing_arm64.tar.gz
backup="$work/backup"
stage="$work/stage"
mkdir "$backup" "$stage"
apt-mark showhold > "$backup/original-holds.txt"
tar -tzf "$work/$archive" | awk '
  /^\// || /(^|\/)\.\.(\/|$)/ || ($0 != "./" && $0 !~ /^(\.\/)?usr\//) {
    print "Unsafe archive path: " $0 > "/dev/stderr"
    exit 1
  }
'
tar -xzf "$work/$archive" -C "$stage"
(
  cd "$stage"
  find . \( -type f -o -type l \) -print |
    sed 's|^\./|/|'
) > "$backup/archive-paths.txt"
while IFS= read -r path; do
  if [ -e "$path" ] || [ -L "$path" ]; then
    printf '%s\n' "$path"
  fi
done < "$backup/archive-paths.txt" > "$backup/overwritten-paths.txt"
tar -czpf "$backup/original-files.tar.gz" \
  -P -T "$backup/overwritten-paths.txt"
tar -xzf "$work/$archive" -C /
ldconfig
apt-mark hold libegl-mesa0 libgbm1 libgl1-mesa-dri libglx-mesa0 mesa-libgallium mesa-vulkan-drivers
```

Keep `$work` intact. The hold prevents upgrades of the six core Mesa packages
from replacing files from this direct-extraction build. It does not prevent
other packages or manual actions from changing Mesa-related files.

## Replace the 20261129 build

This older archive does not include ten paths added by
`20261129`. Remove those paths only when they still match the files installed
by that newer archive. The previous installation's
`transition-backup/remove-after-swap.txt` records the paths. In this session,
the ten paths were:

```text
/usr/include/wayland-protocols/xdg-session-management-v1-enum.h
/usr/include/wayland-protocols/xx-cutouts-v1-enum.h
/usr/include/wayland-protocols/xx-hotkey-v1-enum.h
/usr/include/wayland-protocols/xx-image-capture-color-management-v1-enum.h
/usr/include/wayland-protocols/xx-input-method-v2-enum.h
/usr/include/wayland-protocols/xx-keyboard-filter-v1-enum.h
/usr/include/wayland-protocols/xx-text-input-v3-enum.h
/usr/include/wayland-protocols/xx-zones-v1-enum.h
/usr/lib/aarch64-linux-gnu/dri/verisilicon_dri.so
/usr/share/wayland-protocols/staging/xdg-session-management/xdg-session-management-v1.xml
```

Confirm each file against the retained `20261129` archive before deleting it.
If any file differs, stop and inspect it. Do not remove a path merely because
it is absent from the older archive. Replacing libraries while XFCE is running
can leave existing processes using the newer libraries; log out and restart
the graphical session after installation.

Before removing these paths, save them separately so rollback can restore the
newer release too. Download the matching Questing ARM64 asset for
`20261129` and verify SHA-256
`577ee233464a2008c42ab804bc3cb3664875ca6eea26a478a9723f475564ae96`.
Place it in `$work` under the filename used below:

```bash
set -eu
work=/root/mesa-27.0.0-devel-20261025-r2
backup="$work/backup"
newer=mesa-for-android-container_27.0.0-devel-20261129_ubuntu_questing_arm64.tar.gz
curl --fail --location --retry 3 \
  "https://github.com/lfdevs/mesa-for-android-container/releases/download/mesa-27.0.0-devel-20261129/$newer" \
  --output "$work/$newer"
printf '%s  %s\n' \
  577ee233464a2008c42ab804bc3cb3664875ca6eea26a478a9723f475564ae96 \
  "$work/$newer" | sha256sum --check -
cat > "$backup/newer-only-paths.txt" <<'EOF'
/usr/include/wayland-protocols/xdg-session-management-v1-enum.h
/usr/include/wayland-protocols/xx-cutouts-v1-enum.h
/usr/include/wayland-protocols/xx-hotkey-v1-enum.h
/usr/include/wayland-protocols/xx-image-capture-color-management-v1-enum.h
/usr/include/wayland-protocols/xx-input-method-v2-enum.h
/usr/include/wayland-protocols/xx-keyboard-filter-v1-enum.h
/usr/include/wayland-protocols/xx-text-input-v3-enum.h
/usr/include/wayland-protocols/xx-zones-v1-enum.h
/usr/lib/aarch64-linux-gnu/dri/verisilicon_dri.so
/usr/share/wayland-protocols/staging/xdg-session-management/xdg-session-management-v1.xml
EOF
while IFS= read -r path; do
  test -f "$path"
  tar -xOf "$work/$newer" "./${path#/}" | cmp - "$path"
done < "$backup/newer-only-paths.txt"
tar -czpf "$backup/newer-only-files.tar.gz" \
  -P -T "$backup/newer-only-paths.txt"
while IFS= read -r path; do rm -f "$path"; done < "$backup/newer-only-paths.txt"
```

If a comparison fails, stop without deleting the files. On rollback, restore
`newer-only-files.tar.gz` after restoring `original-files.tar.gz`.

## Select KGSL and verify

Log in as the normal container user, start XFCE, and open a terminal in its
graphical session. Check GL, EGL, and Vulkan:

```bash
MESA_LOADER_DRIVER_OVERRIDE=kgsl glxinfo -B
MESA_LOADER_DRIVER_OVERRIDE=kgsl eglinfo -B
VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/freedreno_icd.aarch64.json vulkaninfo --summary
```

Confirm GL reports the expected Adreno renderer and Mesa
`27.0.0-devel`, EGL initializes, and Vulkan lists the Adreno device with
Turnip/Freedreno. `glxinfo` and `eglinfo` need the active display session.
Then launch OpenBot using the repository's normal launcher and test window
redraw, movement, resize, minimize, restore, and uncover behavior. A renderer
string alone does not prove smooth or correct presentation.

Verified after this installation on Adreno 650:

- GLX and X11 EGL report `freedreno`, `FD650`, and Mesa
  `27.0.0-devel (git-b84f02a451)`.
- `vulkaninfo --summary` reports `Turnip Adreno (TM) 650` and the same Mesa
  build.
- EGL Wayland initialization fails in this XFCE X11 session; this guide targets
  X11. `eglinfo` also lists a software device platform, which is not the KGSL
  renderer.

Only after these checks pass, remove the temporary staging directory. Keep the
download and backup for rollback:

```bash
work=/root/mesa-27.0.0-devel-20261025-r2
stage="$work/stage"
rm -rf "$stage"
```

## Roll back to the pre-install files

Stop GUI applications and log out of XFCE before restoring. Run as root in the
same container. This restores the files that existed before installation and
removes installed paths that were absent before it:

This rollback assumes no APT upgrade or manual change has modified Mesa files
since installation. If anything changed, stop and inspect the affected paths
before running the removal loop.

```bash
set -eu
work=/root/mesa-27.0.0-devel-20261025-r2
backup="$work/backup"
while IFS= read -r path; do
  rm -f "$path"
done < "$backup/archive-paths.txt"
tar -xzpf "$backup/original-files.tar.gz" -C /
if [ -f "$backup/newer-only-files.tar.gz" ]; then
  tar -xzpf "$backup/newer-only-files.tar.gz" -C /
fi
ldconfig
for package in libegl-mesa0 libgbm1 libgl1-mesa-dri libglx-mesa0 mesa-libgallium mesa-vulkan-drivers; do
  if ! grep -Fxq "$package" "$backup/original-holds.txt"; then
    apt-mark unhold "$package"
  fi
done
```

This restores pre-install files and APT hold state. Keep XFCE stopped until
restoration completes. If the backup is missing or incomplete, do not delete
Mesa files manually; use the container's package manager to reinstall the
matching distribution packages and inspect archive-added paths separately.

## Known limits

- Direct extraction is not managed by `dpkg`; a package reinstall or upgrade
  can replace its files.
- OpenGL/Vulkan support does not prove Termux:VA video decoding works. That
  also requires a compatible Android-side service and bridge configuration.
- The release is a development build. Keep a working rollback archive and
  verify actual window presentation on the target device.
