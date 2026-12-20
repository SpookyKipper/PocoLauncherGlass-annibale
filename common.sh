# funzioni comuni (sourced)
#
# v4.2-kipper (fix da prove sul campo, POCO F8 Pro / HyperOS 4):
#  - scrittura delle patch indipendente dalla shell: gli ottali sono
#    precalcolati in PATCHES, passati con printf '%s' (nessuna interpretazione)
#    e scritti con busybox printf. In v4.1 hex2oct passava le sequenze
#    "\300..." per echo e $( ): a seconda della shell echo le interpretava,
#    il byte 00 andava perso e la verifica falliva ("scrittura della patch
#    fallita" da shell manuale, mentre service.sh riusciva).
#  - lock attorno a install_patch: due build concorrenti (ctl manuale +
#    servizio) si contendevano base.apk.tmp e hanno prodotto una copia a
#    0 byte montata sul launcher.
#  - la copia esistente viene riusata solo se dimensione e stato delle patch
#    coincidono (v4.1 riusava qualunque file con un meta valido).
#  - smontaggio per percorso di destinazione: i bind mount in /proc/mounts
#    mostrano il device, non il percorso sorgente. Prima si ferma il launcher
#    (tiene mmap della copia -> EBUSY), poi umount con umount -l di ripiego.
#  - errori di dd e verifiche fallite finiscono nel log.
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
# da li': il suo byte 0 sta a questo offset dell'APK (8.01.03.343, aggiornamento del launcher).
LIB_OFF=$((0x1b40000))

# nome|offset in libapp.so|byte originali (12)|byte patchati (12)|ottali originali (4)|ottali patchati (4)
# verifica sempre 12 byte (3 istruzioni); la scrittura cambia i 4 byte centrali
# blur:      BlurUtilities.isBlurSupported restituisce sempre false, senza leggere
#            impostazioni: add x0,x22,#0x30 (false) -> add x0,x22,#0x20 (true)
# blacklist: isThreeLayerBlurSupported: bl isDeviceBlacklisted -> add x0,x22,#0x30 (false)
# offset trovati diffando la 8.01.03.343 ( RELEASE-8.01.03.343-261102-12081005-R ) con la
# struttura delle funzioni della 8.01.02.9248; entrambe le finestre sono uniche nell'APK
PATCHES="blur|0xa079b0|6e2ffd97c0c20091ef031daa|6e2ffd97c0820091ef031daa|\300\302\000\221|\300\202\000\221
blacklist|0xa07920|ef2100d147000094a0831ff8|ef2100d1c0c20091a0831ff8|\107\000\000\224|\300\302\000\221"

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

# APK attuale del launcher. pm path trova anche APK di sistema mai aggiornati (/product);
# al boot il package manager puo' non essere ancora pronto: il glob resta come fallback.
find_apk() {
  p=$(pm path $PKG 2>/dev/null | sed -n '1s/^package://p')
  [ -f "$p" ] && { echo "$p"; return 0; }
  for f in /data/app/*/$PKG-*/base.apk; do [ -f "$f" ] && { echo "$f"; return 0; }; done
  return 1
}

is_mounted() { grep -qF " $1 " /proc/mounts; }

readhex() { # file offset count
  $BB dd if="$1" bs=1 skip="$2" count="$3" 2>/dev/null | $BB od -An -tx1 -v | tr -d ' \n'
}

patch_info() { # nome -> imposta P_OFF P_ORIG P_NEW P_OCT_ORIG P_OCT_NEW
  # printf '%s\n' con gli argomenti separati dal formato: le sequenze ottali
  # dentro PATCHES arrivano intatte anche su shell il cui echo le interpretasse
  line=$(printf '%s\n' "$PATCHES" | grep "^$1|")
  [ -n "$line" ] || return 1
  P_OFF=$(printf '%s\n' "$line" | cut -d'|' -f2)
  P_ORIG=$(printf '%s\n' "$line" | cut -d'|' -f3)
  P_NEW=$(printf '%s\n' "$line" | cut -d'|' -f4)
  P_OCT_ORIG=$(printf '%s\n' "$line" | cut -d'|' -f5)
  P_OCT_NEW=$(printf '%s\n' "$line" | cut -d'|' -f6)
}

# stato di una patch in un file: patched | unpatched | mismatch
patch_state() { # file nome
  patch_info "$2" || { echo unknown; return; }
  h=$(readhex "$1" $((LIB_OFF + P_OFF)) 12)
  if [ "$h" = "$P_NEW" ]; then echo patched
  elif [ "$h" = "$P_ORIG" ]; then echo unpatched
  else echo mismatch; fi
}

set_patch() { # file nome want (patched | unpatched)
  st=$(patch_state "$1" "$2")
  [ "$st" = "$3" ] && return 0
  [ "$st" = mismatch ] && { log "set_patch($2): byte inattesi in $1, non tocco nulla"; return 1; }
  patch_info "$2" || return 1
  if [ "$3" = patched ]; then oct=$P_OCT_NEW; else oct=$P_OCT_ORIG; fi
  off=$((LIB_OFF + P_OFF + 4))
  # busybox printf interpreta gli ottali nel formato; dd scrive senza troncare
  $BB printf "$oct" | $BB dd of="$1" bs=1 seek=$off count=4 conv=notrunc 2>>"$LOG"
  st2=$(patch_state "$1" "$2")
  [ "$st2" = "$3" ] && return 0
  log "set_patch($2) fallita su $1: ril lettura='$st2' voluta='$3' (offset $off, ottali '$oct')"
  return 1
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

# smonta tutto cio' che e' montato sopra gli APK del launcher.
# NB: i bind mount in /proc/mounts mostrano il device, non il percorso sorgente:
# qui si lavora sul percorso di destinazione. Il launcher tiene mmap la copia:
# fermalo prima o umount risponde EBUSY; umount -l stacca comunque.
unmount_all() {
  n=0
  while [ $n -lt 10 ]; do
    mounts=$(grep -E "MiLauncherGlobal\.apk|/$PKG-" /proc/mounts | cut -d' ' -f2 | sort -u)
    [ -z "$mounts" ] && return 0
    echo "$mounts" | while read -r m; do
      [ -n "$m" ] || continue
      umount "$m" 2>/dev/null || {
        am force-stop $PKG 2>/dev/null
        umount "$m" 2>/dev/null || umount -l "$m" 2>/dev/null
      }
    done
    n=$((n + 1))
  done
  return 1
}

# install_patch con lock: due invocazioni concorrenti (ctl manuale + servizio)
# si contendevano la stessa copia tmp fino a montare un file a 0 byte.
install_patch() {
  mkdir -p "$DATA"
  lock=$DATA/lock
  tries=0
  until mkdir "$lock" 2>/dev/null; do
    now=$(date +%s); old=$(stat -c %Y "$lock" 2>/dev/null || echo 0)
    if [ $((now - old)) -gt 120 ]; then
      rmdir "$lock" 2>/dev/null && log "lock rimosso dopo $((now - old)) s"
      continue
    fi
    tries=$((tries + 1))
    [ $tries -ge 60 ] && { log "install_patch: gia' in corso, rinuncio"; echo busy; return 1; }
    sleep 0.5
  done
  install_patch_locked
  r=$?
  rmdir "$lock" 2>/dev/null
  return $r
}

# prepara la copia patchata e la monta sopra l'APK: echo mounted | original | mismatch | noapk | failed | busy
install_patch_locked() {
  load_config
  apk=$(find_apk) || { echo noapk; return 1; }
  # copie montate su APK vecchi del launcher (aggiornamento) non servono piu'
  grep -E "MiLauncherGlobal\.apk|/$PKG-" /proc/mounts | cut -d' ' -f2 | sort -u | while read -r m; do
    [ "$m" = "$apk" ] || umount -l "$m" 2>/dev/null
  done
  if is_mounted "$apk"; then
    umount "$apk" 2>/dev/null || {
      am force-stop $PKG 2>/dev/null
      umount "$apk" 2>/dev/null || umount -l "$apk" 2>/dev/null
    }
    is_mounted "$apk" && { write_state "$apk" busy; log "impossibile smontare $apk"; echo busy; return 1; }
  fi

  if [ "$PATCH_BLUR" != 1 ] && [ "$PATCH_BLACKLIST" != 1 ]; then
    rm -f "$COPY" "$META"; write_state "$apk" original; log "nessuna patch attiva: APK originale"
    echo original; return 0
  fi

  sig=$(signature "$apk")
  need=0
  [ -f "$COPY" ] || need=1
  [ "$(cat "$META" 2>/dev/null)" = "$sig" ] || need=1
  if [ "$need" = 0 ]; then
    # meta valido ma copia monca o incoerente: si rifà (v4.1 montava copie a 0 byte)
    cs=$(stat -c '%s' "$COPY" 2>/dev/null); as=$(stat -c '%s' "$apk")
    wb=$(patch_state "$COPY" blur 2>/dev/null); wl=$(patch_state "$COPY" blacklist 2>/dev/null)
    if [ "$cs" != "$as" ] || [ "$wb" != "$(want_of "$PATCH_BLUR")" ] || [ "$wl" != "$(want_of "$PATCH_BLACKLIST")" ]; then
      log "copia esistente scartata (dimensione $cs/$as, blur=$wb, lista=$wl): la rifaccio"
      need=1
    fi
  fi

  if [ "$need" = 1 ]; then
    # i byte originali devono esserci: altrimenti e' un'altra versione del launcher
    for n in blur blacklist; do
      if [ "$(patch_state "$apk" $n)" != unpatched ]; then
        rm -f "$COPY" "$META"; write_state "$apk" mismatch
        log "byte inattesi per '$n' in $apk: versione del launcher diversa da 8.01.03.343, non monto nulla"
        echo mismatch; return 1
      fi
    done
    mkdir -p "$DATA/apk"; rm -f "$COPY" "$COPY.tmp"
    # -p: stessa data di modifica dell'originale, cosi' il package manager non lo riverifica
    cp -p "$apk" "$COPY.tmp" || { log "copia di $apk fallita"; rm -f "$COPY.tmp"; echo noapk; return 1; }
    ok=1
    set_patch "$COPY.tmp" blur "$(want_of "$PATCH_BLUR")" || ok=0
    set_patch "$COPY.tmp" blacklist "$(want_of "$PATCH_BLACKLIST")" || ok=0
    [ "$ok" = 1 ] || {
      log "scrittura della patch fallita, copia scartata"
      rm -f "$COPY.tmp" "$COPY" "$META"; write_state "$apk" mismatch
      echo mismatch; return 1
    }
    touch -r "$apk" "$COPY.tmp"
    chown system:system "$COPY.tmp"; chmod 644 "$COPY.tmp"
    ctx=$(stat -c '%C' "$apk" 2>/dev/null) && chcon "$ctx" "$COPY.tmp" || chcon u:object_r:apk_data_file:s0 "$COPY.tmp"
    mv -f "$COPY.tmp" "$COPY"; echo "$sig" > "$META"
    log "copia patchata creata (blur=$PATCH_BLUR, lista nera=$PATCH_BLACKLIST)"
  fi

  mount --bind "$COPY" "$apk" || {
    umount -l "$apk" 2>/dev/null
    mount --bind "$COPY" "$apk" 2>>"$LOG" || {
      write_state "$apk" failed; log "mount fallito su $apk"; echo failed; return 1
    }
  }
  write_state "$apk" mounted; log "copia patchata montata su $apk"
  echo mounted
}
