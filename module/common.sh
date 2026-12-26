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

# Сборка zip без команды zip (на Android её нет): deflate берём из gzip.
# Лимит 2 ГБ: в mksh арифметика 32-битная.
ZIP_MAX=2000000000
bytes() { # число количество_байт : little-endian
  v=$1; k=$2
  while [ $k -gt 0 ]; do
    printf "\\$(printf '%03o' $((v & 255)))"; v=$((v >> 8)); k=$((k-1))
  done
}
zip_dir() { # каталог архив
  zsrc=$1; zout=$2; cd_tmp=$STATE/zip.cd; gz=$2.gz
  : > "$zout"; : > "$cd_tmp"
  off=0; count=0
  (cd "$zsrc" && find . -type f | sed 's|^\./||') > "$STATE/zip.list"
  while IFS= read -r f; do
    usize=$(stat -c %s "$zsrc/$f")
    [ ${#usize} -lt 10 ] || [ ${#usize} = 10 -a "$usize" \< "$ZIP_MAX" ] || return 1
    case "$f" in *.gz|*.apk) level=-1;; *) level=-6;; esac
    gzip $level -c < "$zsrc/$f" > "$gz" || return 1
    [ "$(head -c 4 "$gz" | od -An -tx1 | tr -d ' \n')" = 1f8b0800 ] || return 1
    csize=$(($(stat -c %s "$gz") - 18))
    [ $csize -lt $((ZIP_MAX - off)) ] || return 1
    nlen=$(printf %s "$f" | wc -c)
    {
      printf 'PK\003\004'; bytes 20 2; bytes 0 2; bytes 8 2; bytes 0 2; bytes 33 2
      tail -c 8 "$gz" | head -c 4; bytes $csize 4; bytes $usize 4; bytes $nlen 2; bytes 0 2
      printf %s "$f"
      tail -c +11 "$gz" | head -c $csize
    } >> "$zout" || return 1
    {
      printf 'PK\001\002'; bytes 20 2; bytes 20 2; bytes 0 2; bytes 8 2; bytes 0 2; bytes 33 2
      tail -c 8 "$gz" | head -c 4; bytes $csize 4; bytes $usize 4; bytes $nlen 2
      bytes 0 2; bytes 0 2; bytes 0 2; bytes 0 2; bytes 0 4; bytes $off 4
      printf %s "$f"
    } >> "$cd_tmp" || return 1
    off=$((off + 30 + nlen + csize)); count=$((count+1))
    [ "$(stat -c %s "$zout")" = "$off" ] || return 1
  done < "$STATE/zip.list"
  cdsize=$(stat -c %s "$cd_tmp")
  {
    cat "$cd_tmp"
    printf 'PK\005\006'; bytes 0 2; bytes 0 2; bytes $count 2; bytes $count 2
    bytes $cdsize 4; bytes $off 4; bytes 0 2
  } >> "$zout" || return 1
  [ "$(stat -c %s "$zout")" = $((off + cdsize + 22)) ]
}
