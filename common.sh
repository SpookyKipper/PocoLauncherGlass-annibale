# funzioni comuni (sourced)
#
# v4: la patch non si scrive piu' nella memoria del launcher (gara persa a ogni avvio: la patch
# arrivava a 400-500 ms, il codice Dart legge isBlurSupported da ~250 ms). Si prepara una copia di
# base.apk con i byte gia' cambiati e la si monta (bind mount) sopra l'originale: ogni processo del
# launcher carica libapp.so gia' patchata. L'APK originale non viene toccato; smontare o
# disinstallare il modulo basta per tornare indietro.
PKG=com.mi.android.globallauncher
DATA=${DATA:-/data/adb/poco_folder_blur}
CONF=$DATA/config
LOG=$DATA/patch.log
COPY=$DATA/apk/base.apk      # copia patchata, montata sopra l'APK del launcher
META=$DATA/apk/meta          # da quale APK e con quali patch e' stata fatta la copia
STATE=$DATA/state
BB=/data/adb/ksu/bin/busybox
[ -x "$BB" ] || BB=$(command -v busybox)

# libapp.so e' salvata non compressa dentro base.apk (extractNativeLibs=false) e il linker la mappa
# da li': il suo byte 0 sta a questo offset dell'APK (8.01.02.9248).
LIB_OFF=$((0x528000))

# nome|offset in libapp.so|byte originali|byte patchati
# verifica sempre 12 byte (3 istruzioni); cambia solo quella centrale
# blur:      BlurUtilities.isBlurSupported (0x93ed94) restituisce sempre false, senza leggere
#            impostazioni: add x0,x22,#0x30 (false) -> add x0,x22,#0x20 (true)
# blacklist: isThreeLayerBlurSupported: bl isDeviceBlacklisted -> add x0,x22,#0x30 (false)
PATCHES="blur|0x93edf0|1571fe97c0c20091ef031daa|1571fe97c0820091ef031daa
blacklist|0xa342d0|ef2100d10c000094a0831ff8|ef2100d1c0c20091a0831ff8"

BLACKLIST_DEVICES="chenfeng peridot thor unicorn mayfly diting mondrian zizhan"

log() { mkdir -p "$DATA"; echo "$(date '+%m-%d %H:%M:%S') $*" >> "$LOG"; }

CONF_KEYS="PATCH_BLUR PATCH_BLACKLIST AUTO_REPAIR"

load_config() {
  PATCH_BLUR=1; PATCH_BLACKLIST=0; AUTO_REPAIR=1
  [ -f "$CONF" ] && . "$CONF"
}

save_config() {
  mkdir -p "$DATA"
  : > "$CONF.tmp"
  for k in $CONF_KEYS; do eval "echo $k=\$$k" >> "$CONF.tmp"; done
  mv -f "$CONF.tmp" "$CONF"
}

launcher_pid() { pidof -s $PKG 2>/dev/null; }

screen_on() { dumpsys power 2>/dev/null | grep -m1 -q 'mWakefulness=Awake'; }

launcher_foreground() {
  dumpsys activity activities 2>/dev/null | grep -m1 -E 'topResumedActivity|mResumedActivity' | grep -q "$PKG"
}

restart_launcher() { # $1 = 1: riapri subito la home
  am force-stop $PKG
  [ "$1" = 1 ] && am start -a android.intent.action.MAIN -c android.intent.category.HOME >/dev/null 2>&1
}

# APK attuale del launcher. Senza pm: al boot il package manager puo' non essere ancora pronto.
find_apk() {
  for f in /data/app/*/$PKG-*/base.apk; do [ -f "$f" ] && { echo "$f"; return 0; }; done
  return 1
}

is_mounted() { grep -qF " $1 " /proc/mounts; }

readhex() { # file offset count
  $BB dd if="$1" bs=1 skip="$2" count="$3" 2>/dev/null | $BB od -An -tx1 -v | tr -d ' \n'
}

hex2oct() { # "c0c20091" -> "\300\302\000\221"
  h=$1; out=""
  while [ -n "$h" ]; do b=${h%"${h#??}"}; h=${h#??}; out="$out\\$(printf '%03o' $((0x$b)))"; done
  echo "$out"
}

patch_info() { # nome -> imposta P_OFF P_ORIG P_NEW
  line=$(echo "$PATCHES" | grep "^$1|")
  [ -n "$line" ] || return 1
  P_OFF=$(echo "$line" | cut -d'|' -f2); P_ORIG=$(echo "$line" | cut -d'|' -f3); P_NEW=$(echo "$line" | cut -d'|' -f4)
}

# stato di una patch in un file: patched | unpatched | mismatch
patch_state() { # file nome
  patch_info "$2" || { echo unknown; return; }
  h=$(readhex "$1" $((LIB_OFF + P_OFF)) 12)
  if [ "$h" = "$P_NEW" ]; then echo patched
  elif [ "$h" = "$P_ORIG" ]; then echo unpatched
  else echo mismatch; fi
}

set_patch() { # file nome want
  st=$(patch_state "$1" "$2")
  [ "$st" = "$3" ] && return 0
  [ "$st" = mismatch ] && return 1
  patch_info "$2"
  if [ "$3" = patched ]; then dst=$P_NEW; else dst=$P_ORIG; fi
  printf "$(hex2oct "$(echo "$dst" | cut -c9-16)")" |
    $BB dd of="$1" bs=1 seek=$((LIB_OFF + P_OFF + 4)) count=4 conv=notrunc 2>/dev/null
  [ "$(patch_state "$1" "$2")" = "$3" ]
}

want_of() { [ "$1" = 1 ] && echo patched || echo unpatched; }

# firma dell'APK sorgente + patch volute: se non cambia, la copia esistente e' ancora buona
signature() { # apk
  echo "$1 $(stat -c '%s %Y' "$1") blur=$PATCH_BLUR blacklist=$PATCH_BLACKLIST"
}

write_state() { # apk esito
  printf 'apk=%s\nresult=%s\nstate_blur=%s\nstate_blacklist=%s\napplied=%s\n' "$1" "$2" \
    "$(patch_state "$COPY" blur 2>/dev/null)" "$(patch_state "$COPY" blacklist 2>/dev/null)" \
    "$(date '+%m-%d %H:%M:%S')" > "$STATE"
}

unmount_all() {
  grep -F "/$PKG-" /proc/mounts | cut -d' ' -f2 | while read -r m; do umount "$m" && log "smontato $m"; done
}

# prepara la copia patchata e la monta sopra l'APK: echo mounted | original | mismatch | noapk
install_patch() {
  load_config
  apk=$(find_apk) || { echo noapk; return 1; }
  # le copie montate su APK vecchi (launcher aggiornato) non servono piu'
  grep -F "/$PKG-" /proc/mounts | cut -d' ' -f2 | while read -r m; do [ "$m" = "$apk" ] || umount "$m"; done
  is_mounted "$apk" && umount "$apk"

  if [ "$PATCH_BLUR" != 1 ] && [ "$PATCH_BLACKLIST" != 1 ]; then
    rm -f "$COPY" "$META"; write_state "$apk" original; log "nessuna patch attiva: APK originale"
    echo original; return 0
  fi

  sig=$(signature "$apk")
  if [ ! -f "$COPY" ] || [ "$(cat "$META" 2>/dev/null)" != "$sig" ]; then
    # i byte originali devono esserci: altrimenti e' un'altra versione del launcher
    for n in blur blacklist; do
      if [ "$(patch_state "$apk" $n)" != unpatched ]; then
        rm -f "$COPY" "$META"; write_state "$apk" mismatch
        log "byte inattesi per '$n' in $apk: versione del launcher diversa da 8.01.02.9248, non monto nulla"
        echo mismatch; return 1
      fi
    done
    mkdir -p "$DATA/apk"; rm -f "$COPY" "$COPY.tmp"
    # -p: stessa data di modifica dell'originale, cosi' il package manager non lo riverifica
    cp -p "$apk" "$COPY.tmp" || { log "copia di $apk fallita"; rm -f "$COPY.tmp"; echo noapk; return 1; }
    ok=1
    set_patch "$COPY.tmp" blur "$(want_of "$PATCH_BLUR")" || ok=0
    set_patch "$COPY.tmp" blacklist "$(want_of "$PATCH_BLACKLIST")" || ok=0
    [ "$ok" = 1 ] || { log "scrittura della patch fallita"; rm -f "$COPY.tmp"; echo mismatch; return 1; }
    touch -r "$apk" "$COPY.tmp"
    chown system:system "$COPY.tmp"; chmod 644 "$COPY.tmp"; chcon u:object_r:apk_data_file:s0 "$COPY.tmp"
    mv -f "$COPY.tmp" "$COPY"; echo "$sig" > "$META"
    log "copia patchata creata (blur=$PATCH_BLUR, lista nera=$PATCH_BLACKLIST)"
  fi

  mount --bind "$COPY" "$apk" || { write_state "$apk" failed; log "mount fallito su $apk"; echo failed; return 1; }
  write_state "$apk" mounted; log "copia patchata montata su $apk"
  echo mounted
}
