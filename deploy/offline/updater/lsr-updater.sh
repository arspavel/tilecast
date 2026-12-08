#!/usr/bin/env bash
# Устанавливает обновление, загруженное в Studio. Запускается от root службой
# systemd, когда сервер создаёт system-update/inbox/request.json.
#
#   lsr-updater.sh /etc/lsr-signage/<служба>.conf
#
# В inbox пишет контейнер сервера, поэтому этим файлам не доверяют: пакет
# копируется в закрытую папку и устанавливается, только если подпись
# разработчика верна. Состояние для Studio — в status (туда пишет только root).
set -uo pipefail
umask 022

# shellcheck disable=SC1090
. "${1:?Укажите файл настроек службы}"
: "${INSTALL_DIR:?}" "${KEY:?}" "${WORK:?}" "${PROJECT:?}"
# Тот же проект Compose, что и у действующей установки.
export COMPOSE_PROJECT_NAME="$PROJECT"

INBOX="$INSTALL_DIR/system-update/inbox"
STATUS="$INSTALL_DIR/system-update/status"
REQUEST="$INBOX/request.json"
PACKAGE="$INBOX/package.lsrupdate"
LOG="$STATUS/update.log"
STAGE="$WORK/stage"
STAMP="$(date +%Y%m%d-%H%M%S)"

mkdir -p "$WORK" && chmod 700 "$WORK"
exec 9>"$WORK/lock"
flock -n 9 || exit 0
[ -e "$REQUEST" ] || [ -L "$REQUEST" ] || exit 0

ID=""
if [ -f "$REQUEST" ] && [ ! -L "$REQUEST" ]; then
	ID="$(head -c 4096 "$REQUEST" | grep -o '"id"[[:space:]]*:[[:space:]]*"[0-9a-f-]\{36\}"' | head -1 | grep -o '[0-9a-f-]\{36\}')"
fi
FROM="$(sed -n 's/^TILECAST_IMAGE_TAG=//p' "$INSTALL_DIR/.env" | tail -1 | tr -d '\r')"
TO=""
STARTED="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
FINISHED=false

json_text() { printf '%s' "$1" | tr -d '\000-\037' | sed 's/\\/\\\\/g; s/"/\\"/g'; }
# state <running|succeeded|failed|rolled_back> <этап> [пояснение]
state() {
	local now finished=""
	now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
	case "$1" in succeeded | failed | rolled_back) finished="$now" FINISHED=true ;; esac
	cat > "$STATUS/.state.tmp" <<EOF
{
  "id": "$ID",
  "state": "$1",
  "stage": "$(json_text "$2")",
  "message": "$(json_text "${3:-}")",
  "fromVersion": "$(json_text "$FROM")",
  "toVersion": "$(json_text "$TO")",
  "startedAt": "$STARTED",
  "updatedAt": "$now",
  "finishedAt": "$finished"
}
EOF
	chmod 644 "$STATUS/.state.tmp"
	mv -f "$STATUS/.state.tmp" "$STATUS/state.json"
}
log() { printf '%s\n' "$1" >> "$LOG"; }
cleanup() { rm -rf "$STAGE"; }
fail() {
	log "Ошибка: $1"
	state failed "Обновление не выполнено" "$1"
	exit 1
}
on_exit() {
	$FINISHED || state failed "Обновление прервано" "Служба обновления остановилась, не закончив работу."
	cleanup
}

: > "$LOG" && chmod 644 "$LOG"
state running "Проверка файла обновления"
trap on_exit EXIT
rm -rf -- "$REQUEST"
log "Запрос на обновление принят: $(date '+%d.%m.%Y %H:%M:%S')"

free_kb() { df -Pk "$1" | awk 'NR==2 {print $4}'; }

[ -f "$PACKAGE" ] && [ ! -L "$PACKAGE" ] || fail "файл обновления не найден."
SIZE_KB=$(($(stat -c %s "$PACKAGE") / 1024 + 1))
rm -rf "$STAGE"
mkdir -p "$STAGE"
[ "$(free_kb "$STAGE")" -gt $((SIZE_KB * 5 / 2)) ] || fail "не хватает места в $WORK для проверки обновления."
cp --no-dereference "$PACKAGE" "$STAGE/package" || fail "не удалось прочитать файл обновления."
[ -f "$STAGE/package" ] && [ ! -L "$STAGE/package" ] || fail "файл обновления недопустим."

MEMBERS="$(tar -tf "$STAGE/package" 2>/dev/null | tr '\n' ' ')"
[ "$MEMBERS" = "manifest.json manifest.sig bundle.tar.gz " ] || fail "это не файл обновления LSR signage."
tar -xOf "$STAGE/package" manifest.json | head -c 65536 > "$STAGE/manifest.json"
tar -xOf "$STAGE/package" manifest.sig | head -c 1024 > "$STAGE/manifest.sig"
openssl dgst -sha256 -verify "$KEY" -signature "$STAGE/manifest.sig" "$STAGE/manifest.json" >/dev/null 2>&1 ||
	fail "подпись обновления не прошла проверку."
log "Подпись разработчика проверена."

manifest() { sed -n "s/^[[:space:]]*\"$1\":[[:space:]]*\"\([^\"]*\)\",\{0,1\}[[:space:]]*$/\1/p" "$STAGE/manifest.json" | head -1; }
[ "$(manifest product)" = lsr-signage ] || fail "это обновление другой программы."
TO="$(manifest version)"
[[ "$TO" =~ ^[0-9]+(\.[0-9]+)*([.-][A-Za-z0-9]+)*$ ]] || { TO=""; fail "в обновлении не указана версия."; }
if [[ "$FROM" =~ ^[0-9]+\. ]]; then
	[ "$(printf '%s\n%s\n' "$FROM" "$TO" | sort -V | tail -1)" = "$TO" ] ||
		fail "версия $TO старше установленной ($FROM). Возврат на старую версию из Studio не выполняется."
fi
state running "Проверка файла обновления"

tar -xOf "$STAGE/package" bundle.tar.gz > "$STAGE/bundle.tar.gz" || fail "файл обновления повреждён."
rm -f "$STAGE/package"
[ "$(sha256sum "$STAGE/bundle.tar.gz" | cut -d' ' -f1)" = "$(manifest bundleSha256)" ] ||
	fail "файл обновления повреждён: не совпала контрольная сумма."
log "Контрольная сумма совпала. Версия $TO (установлена $FROM)."

cd "$INSTALL_DIR" || fail "нет папки установки $INSTALL_DIR."
# Нужно место под распакованный комплект и резервную копию базы и медиа.
# Копии из Studio (/data/backups) в копию перед обновлением не входят.
DATA_KB="$(docker compose exec -T server du -sk /data 2>/dev/null | awk 'NR==1 {print $1}')"
STUDIO_KB="$(docker compose exec -T server du -sk /data/backups 2>/dev/null | awk 'NR==1 {print $1}')"
NEED_KB=$((SIZE_KB * 3 + ${DATA_KB:-0} - ${STUDIO_KB:-0}))
[ "$(free_kb "$INSTALL_DIR")" -gt "$NEED_KB" ] ||
	fail "не хватает места на диске: нужно около $((NEED_KB / 1024 / 1024 + 1)) ГБ свободных в $INSTALL_DIR."
DOCKER_ROOT="$(docker info -f '{{.DockerRootDir}}' 2>/dev/null)"
if [ -d "$DOCKER_ROOT" ]; then
	[ "$(free_kb "$DOCKER_ROOT")" -gt $((SIZE_KB * 3)) ] || fail "не хватает места для образов Docker в $DOCKER_ROOT."
fi

state running "Распаковка комплекта"
RELEASE="$INSTALL_DIR/releases/$TO-$STAMP"
mkdir -p "$RELEASE" || fail "не удалось создать $RELEASE."
tar -xzf "$STAGE/bundle.tar.gz" -C "$RELEASE" --no-same-owner || fail "не удалось распаковать комплект."
rm -f "$STAGE/bundle.tar.gz"
UPDATE="$RELEASE/lsr-signage-$TO/update.sh"
[ -f "$UPDATE" ] || fail "в обновлении нет скрипта update.sh."

cp -p .env "$STAGE/previous.env" && cp -p compose.yml "$STAGE/previous.compose.yml" ||
	fail "не удалось сохранить настройки перед обновлением."

state running "Запуск обновления"
bash "$UPDATE" "$INSTALL_DIR" 2>&1 | while IFS= read -r line; do
	log "$line"
	case "$line" in "==> "*) state running "${line#==> }" ;; esac
done
RESULT="${PIPESTATUS[0]}"

wait_ready() {
	local _
	for _ in $(seq 1 60); do
		docker compose exec -T server wget -q -O /dev/null http://127.0.0.1:8080/readyz 2>/dev/null && return 0
		sleep 3
	done
	return 1
}

if [ "$RESULT" = 0 ]; then
	rm -f "$PACKAGE" "$INBOX/package.json"
	state succeeded "Обновление установлено" "Сервер работает на версии $TO."
	log "Готово: версия $TO."
	exit 0
fi

REASON="$(grep -m1 '^Ошибка:' <(tac "$LOG") | sed 's/^Ошибка:[[:space:]]*//')"
# Советы скрипта для консоли здесь не нужны: возврат выполняется сам.
REASON="${REASON%% Журнал:*}"
REASON="${REASON:-скрипт обновления завершился с ошибкой.}"
if cmp -s .env "$STAGE/previous.env" && cmp -s compose.yml "$STAGE/previous.compose.yml"; then
	state failed "Обновление не выполнено" "Сервер не менялся и остаётся на версии $FROM: $REASON"
	exit 1
fi
state running "Возврат на версию $FROM"
log "Возвращаю прежние настройки и версию $FROM."
cp -p "$STAGE/previous.env" .env && cp -p "$STAGE/previous.compose.yml" compose.yml
docker compose up -d --remove-orphans >> "$LOG" 2>&1
if wait_ready; then
	state rolled_back "Выполнен возврат на версию $FROM" "Новая версия не запустилась: $REASON"
else
	state failed "Сервер не запустился" "Не удалось вернуть версию $FROM. Нужен администратор: docker compose logs server."
fi
exit 1
