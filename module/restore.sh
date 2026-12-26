#!/system/bin/sh
# restore.sh verify <копия> | flash <копия> <раздел...> | <копия> [modules] [lsposed]
. "${0%/*}/common.sh"
MODE=restore
case "$1" in verify|flash) MODE=$1; shift;; esac
NAME=$1; shift
valid_name "$NAME" && [ -e "$OUT/$NAME" ] || { echo "Копия не найдена"; exit 1; }
DIR=$OUT/$NAME
lock
case "$NAME" in *.zip)
  DIR=$OUT/.restore.$$
  trap 'rm -rf "${OUT:?}/.restore.$$" "${STATE:?}/lock"' EXIT
  status run 5 "Распаковка архива"
  mkdir -p "$DIR" && unzip -q -o -d "$DIR" "$OUT/$NAME" || { log "ОШИБКА: архив повреждён или нет места"; status error 0 "Не удалось распаковать архив"; exit 1; }
;; esac
finish() {
  if [ $ERRORS -eq 0 ]; then status done 100 "$1"; exit 0
  else status error 100 "Есть ошибки ($ERRORS), см. журнал"; exit 1; fi
}
sum_of() { sha256sum < "$1" | cut -d' ' -f1; }
saved_sum() { awk -v f="$1.img" '$2==f{print $1}' "$DIR/partitions/SHA256SUMS"; }

if [ $MODE = verify ]; then
  status run 30 "Проверка"
  if [ -f "$DIR/partitions/SHA256SUMS" ]; then
    (cd "$DIR/partitions" && sha256sum -c SHA256SUMS >/dev/null 2>&1) && log "суммы разделов совпали" || fail "суммы разделов не совпали"
  fi
  for f in "$DIR"/*.tar.gz "$DIR"/modules/*.tar.gz "$DIR"/apps/*/*.tar.gz; do
    [ -f "$f" ] || continue
    tar -tzf "$f" >/dev/null 2>&1 || fail "повреждён ${f#$DIR/}"
  done
  finish "Копия цела"
fi

if [ $MODE = flash ]; then
  info() { sed -n "s/^$1=//p" "$DIR/info.txt"; }
  refuse() { fail "$1"; status error 0 "$1"; exit 1; }
  [ -n "$(info device)" ] && [ "$(info device)" = "$(getprop ro.product.device)" ] || refuse "Копия с другого устройства"
  [ $# -gt 0 ] || refuse "Разделы не выбраны"
  SAME=0
  [ -n "$(info fingerprint)" ] && [ "$(info fingerprint)" = "$(getprop ro.build.fingerprint)" ] && SAME=1
  # сначала проверяем всё, потом пишем
  for n in "$@"; do
    valid_name "$n" || refuse "Неверное имя раздела"
    img=$DIR/partitions/$n.img
    [ -f "$img" ] && [ -e "$BYNAME/$n" ] || refuse "Нет образа или раздела $n"
    case "${n%_[ab]}" in
      abl|xbl|xbl_config|uefi|uefisecapp|tz|hyp|aop|devcfg|keymaster)
        [ $SAME = 1 ] || refuse "$n: прошивка телефона изменилась, загрузчик из старой копии может убить телефон";;
    esac
    [ "$(stat -c %s "$img")" = "$(part_size "$BYNAME/$n")" ] || refuse "$n: размер не совпадает"
    [ -n "$(saved_sum "$n")" ] && [ "$(sum_of "$img")" = "$(saved_sum "$n")" ] || refuse "$n: образ повреждён"
  done
  SAFE=$OUT/_before_flash/$(date '+%Y-%m-%d_%H-%M-%S')
  mkdir -p "$SAFE" || refuse "Не создать папку для страховочной копии"
  i=0
  for n in "$@"; do
    i=$((i+1)); img=$DIR/partitions/$n.img; dev=$BYNAME/$n
    status run $((i*95/$#)) "Прошивка $n. Не выключайте телефон"
    if [ "$(sum_of "$dev")" = "$(saved_sum "$n")" ]; then log "$n уже совпадает с копией"; continue; fi
    dd if="$dev" of="$SAFE/$n.img" bs=4194304 2>/dev/null && [ "$(sum_of "$SAFE/$n.img")" = "$(sum_of "$dev")" ] \
      || refuse "$n: не удалось сохранить текущий образ, запись отменена"
    blockdev --setrw "$dev" 2>/dev/null
    dd if="$img" of="$dev" bs=4194304 conv=notrunc,fsync 2>/dev/null
    sync; echo 3 2>/dev/null > "$R/proc/sys/vm/drop_caches"
    if [ "$(sum_of "$dev")" = "$(saved_sum "$n")" ]; then log "прошит $n"
    else
      dd if="$SAFE/$n.img" of="$dev" bs=4194304 conv=notrunc,fsync 2>/dev/null; sync
      refuse "$n: запись не прошла, возвращён прежний образ. Не перезагружайтесь, проверьте журнал"
    fi
  done
  finish "Разделы прошиты. Перезагрузите телефон"
fi

WHAT=" $* "
want() { case "$WHAT" in *" $1 "*) return 0;; esac; return 1; }

if want modules; then
  status run 10 "Восстановление модулей"
  mkdir -p "$MODS"
  for f in "$DIR"/modules/*.tar.gz; do
    [ -f "$f" ] || continue
    id=${f##*/}; id=${id%.tar.gz}
    valid_name "$id" || continue
    rm -rf "${STATE:?}/restore_tmp"; mkdir -p "$STATE/restore_tmp"
    if tar -C "$STATE/restore_tmp" -xzpf "$f" && [ -f "$STATE/restore_tmp/$id/module.prop" ]; then
      rm -rf "${MODS:?}/${id:?}" && mv "$STATE/restore_tmp/$id" "$MODS/$id" && log "модуль $id"
      [ -d "$MODS/$id/system" ] && chcon -R u:object_r:system_file:s0 "$MODS/$id/system" 2>/dev/null
    else fail "модуль $id"; fi
    rm -rf "${STATE:?}/restore_tmp"
  done
  [ -f "$DIR/ksu.allowlist" ] && [ -d "$ADB/ksu" ] && cp "$DIR/ksu.allowlist" "$ADB/ksu/.allowlist" && log "список root-доступа"
fi

install_apks() {
  sid=$(pm install-create -r </dev/null | sed -n 's/.*\[\([0-9]*\)\].*/\1/p')
  [ -n "$sid" ] || return 1
  k=0
  for apk in "$1"/*.apk; do
    k=$((k+1))
    cat "$apk" | pm install-write -S "$(stat -c %s "$apk")" "$sid" "s$k" - >/dev/null || { pm install-abandon "$sid" </dev/null; return 1; }
  done
  pm install-commit "$sid" </dev/null | grep -q Success
}
unpack() { # архив каталог uid
  [ -f "$1" ] || return 0
  [ -d "$2" ] || return 1
  tar -C "$2" -xzpf "$1" && chown -R "$3:$3" "$2" || return 1
  restorecon -RF "$2" 2>/dev/null
  return 0
}
if want lsposed; then
  i=0; total=$(ls "$DIR/apps" 2>/dev/null | wc -l)
  for a in "$DIR"/apps/*; do
    [ -d "$a" ] || continue
    pkg=${a##*/}; valid_name "$pkg" || continue
    i=$((i+1))
    status run $((20 + i*65/total)) "$pkg ($i из $total)"
    if ! pm path "$pkg" </dev/null >/dev/null 2>&1; then
      install_apks "$a/apk" || { fail "установка $pkg"; continue; }
    fi
    am force-stop "$pkg" </dev/null >/dev/null 2>&1
    d=$R/data/data/$pkg
    [ -d "$d" ] || { fail "нет папки данных $pkg"; continue; }
    uid=$(stat -c %u "$d")
    unpack "$a/data.tar.gz" "$d" "$uid" || fail "данные $pkg"
    unpack "$a/data_de.tar.gz" "$R/data/user_de/0/$pkg" "$uid" || fail "DE-данные $pkg"
    if [ -f "$a/xprefs.tar.gz" ]; then
      for base in "$R"/data/misc/*/prefs; do
        [ -d "$base" ] || continue
        mkdir -p "$base/$pkg"
        unpack "$a/xprefs.tar.gz" "$base/$pkg" "$uid" || fail "XSharedPreferences $pkg"
        break
      done
    fi
    log "приложение $pkg"
  done
  if [ -f "$DIR/lspd.tar.gz" ]; then
    status run 92 "Настройки LSPosed"
    mkdir -p "$ADB/lspd"
    rm -rf "${ADB:?}/lspd/config.before_restore"
    [ -d "$ADB/lspd/config" ] && mv "$ADB/lspd/config" "$ADB/lspd/config.before_restore"
    if tar -C "$ADB/lspd" -xzpf "$DIR/lspd.tar.gz"; then log "настройки LSPosed"
    else
      fail "настройки LSPosed"
      if [ -d "$ADB/lspd/config.before_restore" ]; then
        rm -rf "${ADB:?}/lspd/config"; mv "$ADB/lspd/config.before_restore" "$ADB/lspd/config"
      fi
    fi
  fi
fi
finish "Восстановлено. Перезагрузите телефон"
