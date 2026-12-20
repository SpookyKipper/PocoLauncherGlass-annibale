#!/system/bin/sh
DATA=/data/adb/poco_folder_blur
PKG=com.mi.android.globallauncher
# i bind mount in /proc/mounts mostrano il device, non il percorso sorgente:
# si smonta dal percorso di destinazione, con umount -l come ripiego.
# il launcher tiene mmap la copia: fermalo prima (EBUSY).
am force-stop $PKG 2>/dev/null
n=0
while grep -qE "MiLauncherGlobal\.apk|/$PKG-" /proc/mounts && [ $n -lt 10 ]; do
  grep -E "MiLauncherGlobal\.apk|/$PKG-" /proc/mounts | cut -d' ' -f2 | sort -u | while read -r m; do
    [ -n "$m" ] || continue
    umount "$m" 2>/dev/null || umount -l "$m" 2>/dev/null
  done
  n=$((n + 1))
done
if [ -f "$DATA/material_style.orig" ]; then
  o=$(cat "$DATA/material_style.orig")
  if [ "$o" = null ]; then settings delete secure material_style; else settings put secure material_style "$o"; fi
fi
rm -rf "$DATA"
