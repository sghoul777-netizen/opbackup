#!/system/bin/sh
# backup.sh [parts] [fullfw] [modules] [lsposed] [auto] [curslot]
. "${0%/*}/common.sh"
[ $# -eq 0 ] && set -- parts modules lsposed
WHAT=" $* "
want() { case "$WHAT" in *" $1 "*) return 0;; esac; return 1; }
lock

NAME=$(date '+%Y-%m-%d_%H-%M-%S')
TMP=$OUT/.$NAME.part
mkdir -p "$TMP" || { status error 0 "Нет доступа к памяти"; exit 1; }
: > "$OUT/.nomedia"
status run 1 "Подготовка"
for d in "$OUT"/.*.part "$OUT"/.restore.*; do  # остатки прерванных операций
  [ -e "$d" ] && [ "$d" != "$TMP" ] && rm -rf "${d:?}"
done
SLOT=$(getprop ro.boot.slot_suffix)

is_critical() {
  case "${1%_[ab]}" in
    boot|init_boot|vendor_boot|vendor_kernel_boot|recovery|dtbo|vbmeta|vbmeta_system|vbmeta_vendor) return 0;;
    abl|xbl|xbl_config|uefi|uefisecapp) return 0;;
    persist|modemst1|modemst2|fsg|fsc|ocdt|oplusreserve*|oplusstanvbk*|oplus_sec*|devinfo|frp) return 0;;
  esac
  return 1
}
is_skipped() {
  case "$1" in userdata|super|metadata|cache|rawdump|logdump|sd[a-z]|sd[a-z][0-9]*|mmcblk*) return 0;; esac
  # во время OTA неактивный слот переписывается — берём только текущий
  if want curslot && [ -n "$SLOT" ]; then
    case "$1" in *_a|*_b) case "$1" in *"$SLOT") ;; *) return 0;; esac;; esac
  fi
  return 1
}
if want parts || want fullfw; then
  mkdir -p "$TMP/partitions"
  LIST=
  for p in "$BYNAME"/*; do
    [ -e "$p" ] || continue
    n=${p##*/}
    is_skipped "$n" && continue
    want fullfw || is_critical "$n" || continue
    LIST="$LIST $n"
  done
  [ -z "$LIST" ] && fail "разделы не найдены"
  total=$(echo $LIST | wc -w); i=0
  for n in $LIST; do
    i=$((i+1))
    status run $((2 + i*48/total)) "Раздел $n ($i из $total)"
    size=$(part_size "$BYNAME/$n")
    if [ "${size:-0}" -gt 1073741824 ]; then log "пропущен $n: больше 1 ГБ"; continue; fi
    if [ $((size/1024 + 204800)) -gt "$(free_kb "$TMP")" ]; then fail "мало места для $n"; continue; fi
    img=$TMP/partitions/$n.img
    if dd if="$BYNAME/$n" of="$img" bs=4194304 2>/dev/null && [ "$(stat -c %s "$img")" = "$size" ]; then
      (cd "$TMP/partitions" && sha256sum "$n.img" >> SHA256SUMS)
      log "раздел $n"
    else
      rm -f "$img"; fail "не удалось прочитать $n"
    fi
  done
fi

if want modules; then
  status run 55 "Root-модули"
  mkdir -p "$TMP/modules"
  for m in "$MODS"/*; do
    [ -f "$m/module.prop" ] || continue
    id=${m##*/}
    [ "$id" = phonebackup ] && continue
    if tar -C "$MODS" -czf "$TMP/modules/$id.tar.gz" "$id"; then log "модуль $id"
    else rm -f "$TMP/modules/$id.tar.gz"; fail "модуль $id"; fi
  done
  [ -f "$ADB/ksu/.allowlist" ] && cp "$ADB/ksu/.allowlist" "$TMP/ksu.allowlist" && log "список root-доступа KernelSU"
fi

is_xposed() {
  unzip -l "$1" 2>/dev/null | grep -qE '(assets/xposed_init|META-INF/xposed/(module\.prop|java_init\.list))'
}
apks_of() { pm path "$1" </dev/null | sed 's/^package://' | tr -d '\r'; }
pack_dir() { # каталог архив : без кэша и ссылки lib
  ( cd "$1" || exit 2
    out=$2; set --
    for e in * .[!.]*; do
      [ -e "$e" ] || continue
      case "$e" in cache|code_cache|lib) continue;; esac
      set -- "$@" "$e"
    done
    [ $# -eq 0 ] && exit 0
    tar -czf "$out" "$@" )
}
if want lsposed; then
  status run 65 "Поиск LSPosed-модулей"
  mkdir -p "$TMP/apps"
  PKGS=$(pm list packages -3 </dev/null | sed 's/^package://' | tr -d '\r')
  [ -z "$PKGS" ] && fail "не получен список приложений"
  FOUND=
  for pkg in $PKGS; do
    for apk in $(apks_of "$pkg"); do
      if is_xposed "$R$apk"; then FOUND="$FOUND $pkg"; break; fi
    done
  done
  total=$(echo $FOUND | wc -w); i=0
  [ "$total" = 0 ] && log "LSPosed-модули не найдены"
  for pkg in $FOUND; do
    i=$((i+1))
    status run $((68 + i*25/total)) "$pkg ($i из $total)"
    a=$TMP/apps/$pkg; mkdir -p "$a/apk"
    for apk in $(apks_of "$pkg"); do cp "$R$apk" "$a/apk/" || fail "APK $pkg"; done
    want auto || am force-stop "$pkg" </dev/null >/dev/null 2>&1
    if [ -d "$R/data/data/$pkg" ]; then pack_dir "$R/data/data/$pkg" "$a/data.tar.gz" || fail "данные $pkg"; fi
    if [ -d "$R/data/user_de/0/$pkg" ]; then pack_dir "$R/data/user_de/0/$pkg" "$a/data_de.tar.gz" || fail "DE-данные $pkg"; fi
    for x in "$R"/data/misc/*/prefs/"$pkg"; do
      [ -d "$x" ] && { pack_dir "$x" "$a/xprefs.tar.gz" || fail "XSharedPreferences $pkg"; break; }
    done
    log "приложение $pkg"
  done
  status run 94 "Настройки LSPosed"
  parts=
  for e in config modules; do [ -e "$ADB/lspd/$e" ] && parts="$parts $e"; done
  if [ -z "$parts" ]; then fail "настройки LSPosed (/data/adb/lspd) не найдены"
  elif tar -C "$ADB/lspd" -czf "$TMP/lspd.tar.gz" $parts; then log "настройки и области действия LSPosed"
  else fail "настройки LSPosed"; fi
fi

{
  echo "device=$(getprop ro.product.device)"
  echo "fingerprint=$(getprop ro.build.fingerprint)"
  echo "slot=$SLOT"
  echo "what=$*"
  echo "errors=$ERRORS"
} > "$TMP/info.txt"
cp "$STATE/log" "$TMP/log.txt"
status run 96 "Сжатие в zip"
ZIP=$OUT/.$NAME.zip.part
if zip_dir "$TMP" "$ZIP" && mv "$ZIP" "$OUT/$NAME.zip"; then
  rm -rf "${TMP:?}"
  log "Архив: PhoneBackup/$NAME.zip"
else
  rm -f "$ZIP"
  mv "$TMP" "$OUT/$NAME"
  log "zip не собран (больше 2 ГБ или нет места), копия оставлена папкой $NAME"
fi
rm -f "$ZIP.gz" "$STATE/zip.cd" "$STATE/zip.list"

info_of() {
  case "$1" in *.zip) unzip -p "$OUT/$1" info.txt;; *) cat "$OUT/$1/info.txt";; esac 2>/dev/null
}
# оставить KEEP последних копий; самая свежая без ошибок не удаляется никогда
KEEP=3
[ -f "$STATE/config" ] && . "$STATE/config"
if [ "$KEEP" -gt 0 ]; then
  n=0; good=0
  for d in $(ls -1r "$OUT" | grep -E '^[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{2}-[0-9]{2}-[0-9]{2}(\.zip)?$'); do
    n=$((n+1))
    if [ $good = 0 ] && info_of "$d" | grep -qx 'errors=0'; then good=1; continue; fi
    [ $n -le "$KEEP" ] && continue
    rm -rf "${OUT:?}/${d:?}" && log "удалена старая копия $d"
  done
fi
if [ $ERRORS -eq 0 ]; then status done 100 "Готово: $NAME"
else status error 100 "Сохранено с ошибками ($ERRORS), см. журнал"; exit 1; fi
