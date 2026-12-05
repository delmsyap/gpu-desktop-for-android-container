# Install Android-container Mesa on Ubuntu Questing

This procedure targets Ubuntu 25.10 Questing on ARM64. It installs Mesa system-wide inside the Linux container. It does not install anything on the Android host.

## Release

Use the matching asset from the [`mesa-27.0.0-devel-20261129` release](https://github.com/lfdevs/mesa-for-android-container/releases/tag/mesa-27.0.0-devel-20261129):

```text
mesa-for-android-container_27.0.0-devel-20261129_ubuntu_questing_arm64.tar.gz
SHA-256 577ee233464a2008c42ab804bc3cb3664875ca6eea26a478a9723f475564ae96
```

Do not substitute the later `-r1` release: it has no Questing build.

## Install

Run these commands inside the Questing container, as root. Stop graphical applications first. The backup includes every existing file the archive will replace.

```bash
set -eu
archive=/tmp/mesa-for-android-container_27.0.0-devel-20261129_ubuntu_questing_arm64.tar.gz
backup="/root/mesa-backup-27.0.0-devel-20261129"
stage=$(mktemp -d)
mkdir -p "$backup"
curl -fL --retry 3 \
  'https://github.com/lfdevs/mesa-for-android-container/releases/download/mesa-27.0.0-devel-20261129/mesa-for-android-container_27.0.0-devel-20261129_ubuntu_questing_arm64.tar.gz' \
  -o "$archive"
apt-mark showhold > "$backup/original-holds.txt"
printf '%s  %s\n' \
  577ee233464a2008c42ab804bc3cb3664875ca6eea26a478a9723f475564ae96 \
  "$archive" | sha256sum -c -
tar -tzf "$archive" | awk '
  /^\// || /(^|\/)\.\.(\/|$)/ { print "Unsafe archive path: " $0 > "/dev/stderr"; exit 1 }
'
tar -xzf "$archive" -C "$stage"
(
  cd "$stage"
  find . \( -type f -o -type l \) -print |
    sed 's|^\./|/|' |
    while IFS= read -r path; do
      if [ -e "$path" ] || [ -L "$path" ]; then printf '%s\n' "$path"; fi
    done
) > "$backup/overwritten-paths.txt"
tar -czpf "$backup/original-files.tar.gz" \
  -P -T "$backup/overwritten-paths.txt"
tar -xzf "$archive" -C /
ldconfig
apt-mark hold libegl-mesa0 libgbm1 libgl1-mesa-dri libglx-mesa0 mesa-libgallium mesa-vulkan-drivers
rm -rf "$stage"
```

Keep the backup until GL, EGL, and Vulkan checks pass. The archive contains Mesa libraries, KGSL and Turnip drivers, Vulkan ICD metadata, and Termux:VA support files.

## Verify

Run from a graphical session with its normal display environment:

```bash
MESA_LOADER_DRIVER_OVERRIDE=kgsl glxinfo -B
MESA_LOADER_DRIVER_OVERRIDE=kgsl eglinfo -B
VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/freedreno_icd.aarch64.json vulkaninfo --summary
```

Confirm the OpenGL renderer reports the device and Mesa version, EGL initializes, and Vulkan reports the Adreno GPU with Turnip/Freedreno. `glxinfo` requires a working X display.

## Roll back

Restore only after stopping graphical applications. Replace the backup path with the directory created during installation.

```bash
set -eu
backup=/root/mesa-backup-27.0.0-devel-20261129
while IFS= read -r path; do rm -f "$path"; done < "$backup/overwritten-paths.txt"
tar -xzpf "$backup/original-files.tar.gz" -C /
ldconfig
for package in libegl-mesa0 libgbm1 libgl1-mesa-dri libglx-mesa0 mesa-libgallium mesa-vulkan-drivers; do
  if ! grep -Fxq "$package" "$backup/original-holds.txt"; then apt-mark unhold "$package"; fi
done
```

This restores files that existed before installation and removes newly installed files listed by the release archive. It also restores the prior hold state for the six Mesa packages.

## Limits

This is a development build installed over distribution Mesa files. It is not managed as a Debian package, so package upgrades can replace parts of it. Back up first and keep the rollback archive. OpenGL acceleration does not imply video decoding support; Termux:VA also needs its host service and matching bridge configuration.
