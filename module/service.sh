#!/system/bin/sh
# расписание и бекап при установке OTA
MODDIR=${0%/*}
until [ "$(getprop sys.boot_completed)" = 1 ]; do sleep 10; done
. "$MODDIR/common.sh"

ota_active() {
  [ -n "$(ls -A "$R/data/ota_package" 2>/dev/null | grep -E '\.(zip|bin)$')" ] && return 0
  [ -e "$R/data/misc/update_engine/prefs/update-state-next-operation" ]
}

tick() {
  [ "$(getprop sys.user.0.ce_available)" = true ] || return 0  # память зашифрована до разблокировки
  INTERVAL=7; OTA=1; KEEP=3
  [ -f "$STATE/config" ] && . "$STATE/config"
  now=$(date +%s)
  if [ "$OTA" = 1 ] && ota_active; then
    if [ ! -f "$STATE/ota_done" ]; then
      sh "$MODDIR/backup.sh" parts modules lsposed auto curslot >/dev/null 2>&1
      rc=$?
      [ $rc = 3 ] || : > "$STATE/ota_done"  # 3 = занято, повторить
    fi
  else
    rm -f "$STATE/ota_done"
  fi
  if [ "$INTERVAL" -gt 0 ]; then
    last=$(cat "$STATE/last" 2>/dev/null || echo 0)
    if [ $((now - last)) -ge $((INTERVAL*86400)) ]; then
      echo "$now" > "$STATE/last"
      # при ошибке повторить через 6 часов, а не каждую минуту
      sh "$MODDIR/backup.sh" parts modules lsposed auto >/dev/null 2>&1 || echo $((now - INTERVAL*86400 + 21600)) > "$STATE/last"
    fi
  fi
}
while :; do tick; sleep 60; done
