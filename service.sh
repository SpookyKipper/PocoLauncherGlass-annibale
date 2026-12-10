#!/system/bin/sh
MODDIR=${0%/*}
. "$MODDIR/common.sh"
load_config; save_config   # porta il file di configurazione alle chiavi della v4

# /data/app e' leggibile gia' a late_start; il launcher di solito parte dopo
i=0
while ! find_apk >/dev/null && [ $i -lt 240 ]; do sleep 0.5; i=$((i + 1)); done
before=$(launcher_pid)
r=$(install_patch)
log "avvio: $r"
# partito prima del mount: ha in memoria l'APK originale, va riavviato una volta
if [ "$r" = mounted ] && [ -n "$before" ]; then
  log "il launcher era gia' avviato (pid $before), lo riavvio"
  restart_launcher 0
fi

# protezione: se dopo il mount il launcher crasha di continuo, torno all'APK originale
if [ "$r" = mounted ]; then
  seen=""; n=0; t=0
  while [ $t -lt 45 ]; do
    p=$(launcher_pid)
    if [ -n "$p" ]; then case " $seen " in *" $p "*) ;; *) seen="$seen $p"; n=$((n + 1)) ;; esac; fi
    sleep 2; t=$((t + 1))
  done
  if [ $n -ge 5 ]; then
    unmount_all; write_state "$(find_apk)" guard
    log "il launcher si e' riavviato $n volte in 90 s: smontata la copia patchata"
    restart_launcher 0
  fi
fi

# sorveglianza leggera, ogni 10 s:
# - launcher aggiornato (nuovo APK): rimonto quando non lo stai usando
# - blur di sistema spento e riacceso (risparmio energetico...): riavvio il launcher
last=""; pending=0
snapshot() {
  b=$(settings get secure background_blur_enable 2>/dev/null)
  l=$(settings get global low_power 2>/dev/null)
  # durante lo spegnimento "settings" risponde con errori: niente istantanea
  case "$b$l" in *[!0-9nul]*) return 1 ;; esac
  echo "$b $l"
}
while true; do
  sleep 10
  load_config
  apk=$(find_apk) || continue
  need=0
  if [ "$PATCH_BLUR" = 1 ] || [ "$PATCH_BLACKLIST" = 1 ]; then is_mounted "$apk" || need=1; fi
  if [ "$need" = 1 ] && ! launcher_foreground; then
    r=$(install_patch); log "nuovo APK del launcher: $r"
    [ "$r" = mounted ] && restart_launcher 0
  fi
  [ "$AUTO_REPAIR" = 1 ] && [ "$PATCH_BLUR" = 1 ] || { last=""; pending=0; continue; }
  s=$(snapshot) || continue
  if [ -n "$last" ] && [ "$s" != "$last" ]; then
    log "blur/risparmio energetico: $last -> $s"; pending=1
  fi
  last=$s
  # riparo solo a blur di nuovo attivo e fuori dal risparmio energetico
  if [ "$pending" = 1 ] && [ "$s" = "1 0" ]; then
    if ! screen_on || ! launcher_foreground; then
      pending=0; log "riparazione: riavvio il launcher"; restart_launcher 0
    fi
  fi
done
