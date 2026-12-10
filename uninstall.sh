#!/system/bin/sh
DATA=/data/adb/poco_folder_blur
PKG=com.mi.android.globallauncher
grep -F "/$PKG-" /proc/mounts | cut -d' ' -f2 | while read -r m; do umount "$m"; done
if [ -f "$DATA/material_style.orig" ]; then
  o=$(cat "$DATA/material_style.orig")
  if [ "$o" = null ]; then settings delete secure material_style; else settings put secure material_style "$o"; fi
fi
rm -rf "$DATA"
