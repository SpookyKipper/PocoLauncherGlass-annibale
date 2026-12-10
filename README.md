# POCO Launcher Full Glass Unlocked

A KernelSU module that turns on the native blur and glass effects of the POCO Launcher on HyperOS 4. Folders, the opened folder background and the other launcher surfaces get the HyperOS glass.

Supported launcher: `com.mi.android.globallauncher` version `RELEASE-8.01.02.9248`. Other versions are detected and left alone.

## Why a patch is needed

The launcher is a Flutter app. Its Dart code (`libapp.so`) draws glass through the system Flutter engine, but the global build ships with `BlurUtilities.isBlurSupported` hardcoded to return `false`. The function reads no setting or system property, so there is no switch to flip: the code itself has to change.

The patch changes one instruction in that function so it returns `true`:

| Patch | Offset in `libapp.so` | Change |
|---|---|---|
| blur | `0x93edf4` | `add x0, x22, #0x30` (false) to `add x0, x22, #0x20` (true) |
| blacklist (optional) | `0xa342d4` | `bl isDeviceBlacklisted` to `false`, for devices on the launcher's three-layer blur blacklist |

## How it works

`libapp.so` is not extracted on install (`extractNativeLibs=false`). The system maps it straight from inside `base.apk`, stored uncompressed at offset `0x528000`.

At boot, the module:

1. Finds the launcher's `base.apk` in `/data/app`.
2. Checks that the original bytes are at the expected offsets. If they are not, it mounts nothing.
3. Copies `base.apk` to `/data/adb/poco_folder_blur/apk/` with the same size, modification time, owner and SELinux label (`apk_data_file`), and changes the bytes in the copy.
4. Bind-mounts the copy over the original APK.

Every launcher process then loads the patched code from the start. If the launcher was already running when the copy was mounted, it is restarted once.

The original APK is never written. Unmounting, or uninstalling the module, brings the stock launcher back.

Earlier versions wrote the patch into the launcher's memory after it started. The patch arrived 400 to 500 ms after launch, while the Dart code checks blur support from about 250 ms. Folders built before the patch stayed without glass, which is why the effect came and went at random.

## Background checks

After boot, a check runs every 10 seconds:

- **Launcher updated:** if the launcher's APK changes, the copy is rebuilt for it, if the version matches, and mounted while the launcher is not in use.
- **Auto repair (optional):** if the system turns blur off and on again, for example with battery saver, the launcher is restarted when it is not in the foreground. This way no folder stays without glass.
- **Crash guard:** if the launcher restarts 5 times within 90 seconds after mounting, the copy is unmounted.

## Requirements

- HyperOS 4 with POCO Launcher 8.01.02.9248
- KernelSU, KernelSU Next or another root solution that runs `service.sh` and provides busybox

## Install

Download `PocoLauncherFullGlassUnlocked.zip` from Releases, install it in the root manager and reboot.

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
