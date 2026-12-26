#!/system/bin/sh
# R пустой на телефоне (префикс только для тестов)
R=${PB_ROOT:-}
ADB=$R/data/adb
MODS=$ADB/modules
OUT=$R/data/media/0/PhoneBackup
STATE=$ADB/phonebackup
BYNAME=$R/dev/block/by-name
[ -d "$BYNAME" ] || BYNAME=$R/dev/block/bootdevice/by-name
mkdir -p "$STATE"
umask 077

status() { echo "$1|$2|$3" > "$STATE/status.tmp" && mv "$STATE/status.tmp" "$STATE/status"; }
log() { echo "$(date '+%H:%M:%S') $*" >> "$STATE/log"; echo "$*"; }
fail() { ERRORS=$((ERRORS+1)); log "ОШИБКА: $*"; }
ERRORS=0
lock() {
  if ! mkdir "$STATE/lock" 2>/dev/null; then
    if kill -0 "$(cat "$STATE/lock/pid" 2>/dev/null)" 2>/dev/null; then
      echo "Уже выполняется другая операция"; exit 3
    fi
  fi
  echo $$ > "$STATE/lock/pid"
  trap 'rm -rf "${STATE:?}/lock"' EXIT
  trap 'status error 0 "Прервано"; exit 1' INT TERM
  : > "$STATE/log"
}
valid_name() { case "$1" in ''|.*|*[!A-Za-z0-9._-]*) return 1;; esac; }
part_size() { blockdev --getsize64 "$1" 2>/dev/null || stat -Lc %s "$1"; }
free_kb() { df -Pk "$1" | awk 'END{print $4}'; }
