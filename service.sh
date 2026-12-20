#!/system/bin/sh
MODDIR=${0%/*}
. "$MODDIR/common.sh"
load_config; save_config  # porta il file di configurazione alle chiavi correnti

# aspetta il framework: il package manager deve essere pronto e il boot completato
i=0
while { [ "$(getprop sys.boot_completed)" != 1 ] || ! find_apk >/dev/null; } && [ $i -lt 360 ]; do
  sleep 0.5; i=$((i + 1))
done
before=$(launcher_pid)
r=$(install_patch)
log "avvio: $r"
# partito prima del mount: ha in memoria l'APK originale, va riavviato
# (riaprendo la home: cosi' il launcher gira gia' patchato e la guardia
# sotto non vede falsi "processo assente")
if [ "$r" = mounted ] && [ -n "$before" ]; then
  log "il launcher era gia' avviato (pid $before), lo riavvio"
  restart_launcher 1
fi

# protezione: se dopo il mount il launcher e' instabile, torno all'APK originale.
# v4.2 conta anche i campioni senza processo a schermo acceso: un launcher che
# muore sul nascere viene ricreato con pause crescenti e puo' non raggiungere
# mai 5 pid distinti in 90 s (v4.1 in quel caso non interveniva).
if [ "$r" = mounted ]; then
  seen=" "; pids=0; down=0; t=0
  while [ $t -lt 45 ]; do
    p=$(launcher_pid)
    if [ -n "$p" ]; then
      case "$seen" in *" $p "*) ;; *) seen="$seen $p "; pids=$((pids + 1)) ;; esac
    elif screen_on; then
      down=$((down + 1))
    fi
    sleep 2; t=$((t + 1))
  done
  if [ $pids -ge 5 ] || [ $down -ge 15 ]; then
    unmount_all; write_state "$(find_apk)" guard
    log "guardia: launcher instabile ($pids pid distinti, $down campioni senza processo): copia smontata"
    restart_launcher 1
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
