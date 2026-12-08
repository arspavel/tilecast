#!/usr/bin/env bash
# Обновляет уже установленный LSR signage из этого комплекта.
#
# Запуск — из папки действующей установки (там, где лежат compose.yml и .env),
# путь к скрипту — в папке нового комплекта:
#
#   cd ~/lsr-signage-offline-2026.10.29-lsr2
#   sudo /opt/lsr-signage-1.0.0/update.sh
#
# Или с явным указанием папки установки:
#
#   sudo ./update.sh /home/user/lsr-signage-offline-2026.10.29-lsr2
#
# .env, пароли, база и медиафайлы сохраняются. Перед обновлением делается
# резервная копия базы и медиа, прежние compose.yml и .env сохраняются рядом.
set -euo pipefail

BUNDLE="$(cd "$(dirname "$0")" && pwd)"
TARGET="${1:-$PWD}"
cd "$TARGET"
TARGET="$PWD"

fail() { printf 'Ошибка: %s\n' "$1" >&2; exit 1; }
say() { printf '\n==> %s\n' "$1"; }
env_value() { sed -n "s/^$1=//p" .env | tail -1; }
set_env() {
	if grep -q "^$1=" .env; then sed -i "s|^$1=.*|$1=$2|" .env; else printf '%s=%s\n' "$1" "$2" >> .env; fi
}

[ "$TARGET" != "$BUNDLE" ] || fail "это папка нового комплекта. Для первой установки запустите ./install.sh; для обновления перейдите в папку действующей установки или укажите её: sudo $0 <папка установки>."
[ -f compose.yml ] && [ -f .env ] || fail "в $TARGET нет compose.yml и .env. Укажите папку действующей установки: sudo $0 <папка установки>."
command -v docker >/dev/null || fail "Docker не установлен."
docker info >/dev/null 2>&1 || fail "Docker недоступен. Запустите службу docker или выполните скрипт через sudo."
[ -f "$BUNDLE/VERSION" ] || fail "в комплекте нет файла VERSION."
TAG="$(tr -d ' \r\n' < "$BUNDLE/VERSION")"
IMAGES="$BUNDLE/images/lsr-signage-images.tar.gz"
# deploy/lsr/install.sh (installation from the repository) has the images in
# Docker already and sets LSR_IMAGES_LOADED=1.
[ -f "$IMAGES" ] || [ "${LSR_IMAGES_LOADED:-}" = 1 ] || fail "не найден $IMAGES."

if command -v sha256sum >/dev/null && [ -f "$BUNDLE/SHA256SUMS" ]; then
	say "Проверка целостности комплекта"
	(cd "$BUNDLE" && sha256sum -c --quiet SHA256SUMS) || fail "файлы комплекта повреждены, скопируйте архив ещё раз."
fi

# The running server's internet mode survives a compose.yml that reads
# TILECAST_OFFLINE from .env instead of hard-coding it.
CURRENT_OFFLINE="$(docker compose exec -T server printenv TILECAST_OFFLINE 2>/dev/null | tr -d '\r' || true)"

PREVIOUS="$(env_value TILECAST_IMAGE_TAG)"
STAMP="$(date +%Y%m%d-%H%M%S)"
# backup.sh and restore.sh work from the folder they live in, so the new ones
# are copied into the installation first; the old ones are kept alongside.
replace_file() {
	[ -f "$BUNDLE/$1" ] || return 0
	if [ -f "$1" ] && ! cmp -s "$1" "$BUNDLE/$1"; then
		cp "$1" "$1.before-$TAG-$STAMP"
	fi
	cp "$BUNDLE/$1" "$1"
}
replace_file backup.sh
replace_file restore.sh
replace_file cleanup.sh
chmod 755 backup.sh restore.sh cleanup.sh 2>/dev/null || true

if docker compose ps --status running --services 2>/dev/null | grep -qx postgres; then
	say "Резервная копия базы и медиа"
	./backup.sh
fi

cp .env ".env.before-$TAG-$STAMP"
replace_file compose.yml
if ! grep -q '^TILECAST_OFFLINE=' .env; then
	set_env TILECAST_OFFLINE "${CURRENT_OFFLINE:-true}"
fi
grep -q '^HTTPS_PROXY=' .env || set_env HTTPS_PROXY ""
grep -q '^HTTP_PROXY=' .env || set_env HTTP_PROXY ""
grep -q '^NO_PROXY=' .env || set_env NO_PROXY "localhost,127.0.0.1,postgres"

if [ "${LSR_IMAGES_LOADED:-}" != 1 ]; then
	say "Загрузка образов $TAG (минута-две)"
	gunzip -c "$IMAGES" | docker load
fi
set_env TILECAST_IMAGE_TAG "$TAG"
docker compose up -d --remove-orphans

say "Ожидание запуска"
for _ in $(seq 1 60); do
	if docker compose exec -T server wget -q -O /dev/null http://127.0.0.1:8080/readyz 2>/dev/null; then
		if [ -f "$BUNDLE/updater/install-updater.sh" ]; then
			say "Настройка обновления из Studio"
			# Не мешает обновлению: на сервере без systemd остаётся update.sh.
			bash "$BUNDLE/updater/install-updater.sh" "$TARGET" || true
		fi
		printf '\nГотово: LSR signage %s работает (было: %s), TILECAST_OFFLINE=%s.\n' "$TAG" "${PREVIOUS:-?}" "$(env_value TILECAST_OFFLINE)"
		printf 'Обновите Studio в браузере (Ctrl+F5). Плееры LG и Samsung, открытые по ссылке, обновятся после перезапуска приложения;\n'
		printf 'панели LG с установленным IPK переустановите из %s/install/webos/com.lg.app.signage.ipk.\n' "$(env_value TILECAST_PUBLIC_URL)"
		printf 'Откат: cp .env.before-%s-%s .env && docker compose up -d\n' "$TAG" "$STAMP"
		exit 0
	fi
	sleep 3
done
fail "сервер не ответил за 3 минуты. Журнал: docker compose logs server. Откат: cp .env.before-$TAG-$STAMP .env && docker compose up -d (прежняя версия: ${PREVIOUS:-?})."
