# POCO Launcher Full Glass Unlocked (v4.3 fork)

Fork of [LuigiColantuono/PLFGU](https://github.com/LuigiColantuono/PLFGU) updated for the POCO Launcher 8.01.03.343 update, plus a set of reliability fixes from real-world testing on a POCO F8 Pro (HyperOS 4, Android 17, KernelSU via Shark-en temp root).

Supported launcher: `com.mi.android.globallauncher` version `RELEASE-8.01.03.343` (versionCode 801030343). Other versions are detected and left alone.

> [!WARNING]
> **Disclaimer:** This module modifies what the launcher process loads. It refuses to touch any APK whose bytes do not match the expected patch windows, but you are still running third-party code with root. **I am NOT responsible for anything that happens to your device, including but not limited to bricked phones, bootloops, lost data, crashes or any other damage. Use at your own risk.**

## Why a patch is needed

The launcher is a Flutter app. Its Dart code (`libapp.so`) draws glass through the system Flutter engine, but the global build ships with `BlurUtilities.isBlurSupported` hardcoded to return `false`. The function reads no setting or system property, so there is no switch to flip: the code itself has to change.

The patch changes one instruction in that function so it returns `true`:

| Patch | Offset in `libapp.so` | Change |
|---|---|---|
| blur | `0xa079b0` | `add x0, x22, #0x30` (false) to `add x0, x22, #0x20` (true) |
| blacklist (optional) | `0xa07920` | `bl isDeviceBlacklisted` to `false`, for devices on the launcher's blur blacklist |

Both byte windows are unique across the entire 61 MB APK, so there are no false positives. The offsets were located by diffing the updated `libapp.so` against the function structure of the previous release (8.01.02.9248); the upstream repo does not publish offsets for this version yet.

## How it works

`libapp.so` is not extracted on install (`extractNativeLibs=false`). The system maps it straight from inside `base.apk`, stored uncompressed at offset `0x1b40000` in 8.01.03.343.

At boot, the module:

1. Finds the launcher's `base.apk` via `pm path` (works for both `/data/app` updates and the never-updated `/product` install).
2. Checks that the original bytes are at the expected offsets. If they are not, it mounts nothing.
3. Copies `base.apk` to `/data/adb/poco_folder_blur/apk/` with the same size, modification time, owner and SELinux label (`apk_data_file`), and changes the bytes in the copy.
4. Bind-mounts the copy over the original APK.

The original APK is never written. Unmounting, or uninstalling the module, brings the stock launcher back.

## Background checks

After boot, a check runs every 10 seconds:

- **Launcher updated:** if the launcher's APK changes, the copy is rebuilt for it if the version matches, and mounted while the launcher is not in use. A launcher update to an unsupported version is detected and the patch is not mounted (the module logs a mismatch instead).
- **Auto repair (optional):** if the system turns blur off and on again, for example with battery saver, the launcher is restarted when it is not in the foreground.
- **Crash guard:** if the launcher is repeatedly down while the screen is on after mounting, the copy is unmounted and the stock launcher is restored.

## Requirements

- HyperOS 4 with POCO Launcher 8.01.03.343
- KernelSU (tested with SukiSU Nova), KernelSU Next or another root solution that runs `service.sh` and provides busybox

## Install

Download `PocoLauncherFullGlassUnlocked-v4.3-kipper.zip` from Releases, install it in the root manager and reboot. Installing over an older version is supported: the stale copy and any leftover bind mount are cleaned up automatically.

## WebUI

The module page in the root manager shows:

- whether the patched copy is mounted;
- the patch state, the device and the system blur setting;
- the log.

From the same page you can:

- turn the blur and blacklist patches and auto repair on or off;
- restart the launcher;
- remount or unmount the patch;
- try the `material_style` system setting.

## Changelog (this fork)

- **v4.3-kipper:** new patch table for POCO Launcher 8.01.03.343 (`blur` at `0xa079b0`, `blacklist` at `0xa07920`, `libapp.so` at APK offset `0x1b40000`). Installing over an older version invalidates the old copy and rebuilds from the new APK.
- **v4.2-kipper:** shell-independent patch writer (precomputed octal literals written with busybox `printf`, no runtime escape construction, so it works from mksh, sh and the service shell alike); install lock against concurrent builds; copy reuse only when size and patch state match (fixes a 0-byte-copy crash loop); path-based unmount with force-stop and lazy fallback; crash guard counts screen-on launcher-down samples instead of raw pids.
- **v4.1-kipper:** finds the launcher via `pm path` so never-updated `/product` installs are supported; unmount and SELinux label handling fixes.

## Files

| File | Role |
|---|---|
| `common.sh` | Patch table, copy creation and bind mount |
| `service.sh` | Boot mount, crash guard, background checks |
| `ctl.sh` | Commands used by the WebUI and the action button |
| `action.sh` | Restarts the launcher and prints status and log |
| `uninstall.sh` | Unmounts the copy, restores `material_style`, removes module data |
| `webroot/index.html` | WebUI |

Module data and the log are stored in `/data/adb/poco_folder_blur/`.

## Uninstall

Remove the module in the root manager and reboot. The copy is unmounted and its data deleted.

## Credits

Original module and idea: [LuigiColantuono](https://github.com/LuigiColantuono). This fork only updates the patch table for the 8.01.03.343 release and hardens the install/recovery paths.
