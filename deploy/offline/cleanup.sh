#!/usr/bin/env bash
# Удаляет старые копии, сделанные backup.sh (backups/<дата-время>), и старые
# распакованные комплекты обновлений из Studio (releases/<версия>-<дата-время>).
#
#   sudo ./cleanup.sh [папка установки]
#
# Хранится не дольше 30 дней; другой срок — LSR_BACKUP_KEEP_DAYS в .env.
# Самая новая копия и самый новый комплект остаются всегда. Другие файлы и
# папки не трогаются. backup.sh вызывает этот скрипт сам, кроме того его раз
# в сутки запускает служба lsr-signage-cleanup.
set -euo pipefail

DIR="$(cd "${1:-$(dirname "$0")}" && pwd)"
KEEP_DAYS=""
[ -f "$DIR/.env" ] && KEEP_DAYS="$(sed -n 's/^LSR_BACKUP_KEEP_DAYS=//p' "$DIR/.env" | tail -1 | tr -d ' \r')"
KEEP_DAYS="${KEEP_DAYS:-30}"
[[ "$KEEP_DAYS" =~ ^[0-9]+$ ]] && [ "$KEEP_DAYS" -ge 1 ] || {
	echo "LSR_BACKUP_KEEP_DAYS должно быть числом дней не меньше 1; ничего не удалено." >&2
	exit 1
}
CUTOFF="$(date -d "-$KEEP_DAYS days" +%Y%m%d-%H%M%S)"

# prune <папка> <шаблон имени с датой-временем в конце> <проверка целостности>
prune() {
	local root="$1" pattern="$2" check="$3" entry name stamp newest=""
	[ -d "$root" ] || return 0
	# Имена по порядку даты-времени, от новых к старым.
	local names
	names="$(for entry in "$root"/*; do
		name="${entry##*/}"
		if [ -d "$entry" ] && [ ! -L "$entry" ] && [[ "$name" =~ $pattern ]]; then
			printf '%s %s\n' "${name: -15}" "$name"
		fi
	done | sort -r | cut -d' ' -f2-)"
	while IFS= read -r name; do
		[ -n "$name" ] || continue
		# Самая новая исправная копия остаётся, сколько бы ей ни было дней.
		if [ -z "$newest" ] && "$check" "$root/$name"; then
			newest="$name"
			continue
		fi
		stamp="${name: -15}"
		if [[ "$stamp" < "$CUTOFF" ]]; then
			rm -rf -- "${root:?}/$name"
			echo "Удалено (старше $KEEP_DAYS дн.): $root/$name"
		fi
	done <<< "$names"
}

good_backup() { [ -s "$1/database.sql.gz" ] && gzip -t "$1/database.sql.gz" 2>/dev/null; }
any_release() { return 0; }

prune "$DIR/backups" '^[0-9]{8}-[0-9]{6}$' good_backup
prune "$DIR/releases" '^[0-9][A-Za-z0-9._-]*-[0-9]{8}-[0-9]{6}$' any_release
