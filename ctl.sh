#!/system/bin/sh
# interfaccia per WebUI / action
MODDIR=${0%/*}
. "$MODDIR/common.sh"
load_config
case $1 in
  status)
    pid=$(launcher_pid)
    dev=$(getprop ro.product.device)
    apk=$(find_apk)
    echo "pid=$pid"
    echo "device=$dev"
    bl=0; for d in $BLACKLIST_DEVICES; do [ "$d" = "$dev" ] && bl=1; done
    echo "device_blacklisted=$bl"
    if [ -n "$apk" ] && is_mounted "$apk"; then
      echo "libapp=found"
      echo "state_blur=$(patch_state "$apk" blur)"
      echo "state_blacklist=$(patch_state "$apk" blacklist)"
      echo "applied=$(sed -n 's/^applied=//p' "$STATE" 2>/dev/null)"
    else
      echo "libapp=notfound"
      echo "result=$(sed -n 's/^result=//p' "$STATE" 2>/dev/null)"
    fi
    echo "PATCH_BLUR=$PATCH_BLUR"
    echo "PATCH_BLACKLIST=$PATCH_BLACKLIST"
    echo "AUTO_REPAIR=$AUTO_REPAIR"
    echo "blur_enable=$(settings get secure background_blur_enable)"
    echo "material_style=$(settings get secure material_style)"
    echo "material_orig=$(cat "$DATA/material_style.orig" 2>/dev/null)"
    ;;
  set)
    key=$2; val=$3
    case $key in PATCH_BLUR|PATCH_BLACKLIST|AUTO_REPAIR) ;; *) echo "chiave non valida"; exit 1 ;; esac
    case $val in 0|1) ;; *) echo "valore non valido"; exit 1 ;; esac
    eval "$key=$val"; save_config; log "impostazione $key=$val"
    case $key in
      PATCH_BLUR|PATCH_BLACKLIST)
        # la copia cambia: va rifatta, rimontata e il launcher riavviato
        r=$(install_patch); log "nuova configurazione: $r"
        case "$r" in mounted|original) restart_launcher 1 ;; esac
        echo "$r" ;;
      *) echo ok ;;
    esac
    ;;
  apply|restart)
    restart_launcher 1; log "riavvio launcher richiesto"; echo ok ;;
  remount)
    r=$(install_patch); case "$r" in mounted) restart_launcher 1 ;; esac; echo "$r" ;;
  unmount)
    unmount_all && restart_launcher 1 && echo ok || { restart_launcher 1; echo "ancora montato: guarda il log"; }
    ;;
  material)
    val=$2
    case $val in
      restore)
        [ -f "$DATA/material_style.orig" ] || { echo "nessun valore salvato"; exit 1; }
        o=$(cat "$DATA/material_style.orig")
        if [ "$o" = null ]; then settings delete secure material_style >/dev/null; else settings put secure material_style "$o"; fi
        rm -f "$DATA/material_style.orig"; log "material_style ripristinato a $o" ;;
      0|1|2)
        mkdir -p "$DATA"
        if [ ! -f "$DATA/material_style.orig" ]; then
          o=$(settings get secure material_style 2>/dev/null)
          [ -n "$o" ] || { echo "impossibile leggere material_style"; exit 1; }
          echo "$o" > "$DATA/material_style.orig"
        fi
        settings put secure material_style "$val"; log "material_style -> $val" ;;
      *) echo "valore non valido"; exit 1 ;;
    esac
    echo ok
    ;;
  log) tail -n 60 "$LOG" 2>/dev/null ;;
  clearlog) : > "$LOG"; echo ok ;;
  *) echo "uso: ctl.sh status|set K V|apply|restart|remount|unmount|material 0|1|2|restore|log|clearlog"; exit 1 ;;
esac
