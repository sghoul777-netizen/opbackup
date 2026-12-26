#!/system/bin/sh
echo "Бекап: разделы, модули, LSPosed. Не закрывайте окно."
sh "${0%/*}/backup.sh" parts modules lsposed
