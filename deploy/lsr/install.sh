#!/usr/bin/env bash
# Ставит LSR signage прямо из этого репозитория — сразу текущей версии
# (deploy/lsr/VERSION) — или обновляет уже установленный.
#
#   sudo ./deploy/lsr/install.sh                  установка в /opt/lsr-signage
#   sudo ./deploy/lsr/install.sh /путь/к/папке    другая папка установки
#
# Получается та же установка, что из комплекта: резервные копии, их очистка и
# обновление из Studio работают так же. Образ сервера берётся из ghcr.io (нужен
# docker login), а если это не получилось — собирается из исходников на этом
# сервере (нужен интернет, 5–15 минут).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TARGET="${1:-/opt/lsr-signage}"
REGISTRY_IMAGE="${LSR_IMAGE:-ghcr.io/arspavel/lsr-signage}"
POSTGRES_IMAGE="postgres:17-alpine"
PROJECT="${COMPOSE_PROJECT_NAME:-tilecast}"

say() { printf '\n==> %s\n' "$1"; }
fail() { printf 'Ошибка: %s\n' "$1" >&2; exit 1; }

command -v docker >/dev/null || fail "Docker не установлен. Установите Docker Engine и плагин compose."
docker compose version >/dev/null 2>&1 || fail "нет плагина docker compose. Установите docker-compose-plugin."
docker info >/dev/null 2>&1 || fail "Docker недоступен. Запустите службу docker или выполните скрипт через sudo."
VERSION="$(tr -d ' \r\n' < "$ROOT/deploy/lsr/VERSION")"
[[ "$VERSION" =~ ^[A-Za-z0-9._-]+$ ]] || fail "не удалось прочитать версию из deploy/lsr/VERSION."
IMAGE="tilecast/server:$VERSION"

# Новый .env не должен достаться чужим данным: пароль базы записан только в
# .env действующей установки. И обновлять можно только ту папку, из которой
# сервер запущен.
RUNNING_FROM="$(docker ps -a --filter "label=com.docker.compose.project=$PROJECT" \
	--format '{{.Label "com.docker.compose.project.working_dir"}}' | sed -n 1p)"
if [ -n "$RUNNING_FROM" ] && [ "$RUNNING_FROM" != "$(readlink -m "$TARGET")" ]; then
	fail "LSR signage на этом сервере установлен в $RUNNING_FROM. Чтобы обновить его: sudo $0 $RUNNING_FROM"
fi
if [ ! -f "$TARGET/.env" ] && docker volume inspect "${PROJECT}_postgres_data" >/dev/null 2>&1; then
	fail "на этом сервере уже есть база LSR signage (том ${PROJECT}_postgres_data), а в $TARGET нет её настроек (.env). Укажите папку прежней установки."
fi

MODE=install
if [ -f "$TARGET/compose.yml" ] && [ -f "$TARGET/.env" ] && grep -q '^TILECAST_IMAGE_TAG=.' "$TARGET/.env"; then
	MODE=update
fi

if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
	say "Получение образа сервера $VERSION"
	if docker pull "$REGISTRY_IMAGE:$VERSION"; then
		docker tag "$REGISTRY_IMAGE:$VERSION" "$IMAGE"
	else
		say "Из реестра образ получить не удалось: сборка из исходников (5–15 минут)"
		docker build -f "$ROOT/deploy/docker/Dockerfile" -t "$IMAGE" "$ROOT"
	fi
fi
docker image inspect "$POSTGRES_IMAGE" >/dev/null 2>&1 || docker pull "$POSTGRES_IMAGE"

# Те же файлы, что в комплекте, без архива образов: образы уже на месте.
KIT="$(mktemp -d)"
trap 'rm -rf -- "$KIT"' EXIT
mkdir -p "$KIT/updater"
for file in compose.yml env.example install.sh update.sh backup.sh restore.sh cleanup.sh; do
	tr -d '\r' < "$ROOT/deploy/offline/$file" > "$KIT/$file"
done
for file in install-updater.sh lsr-updater.sh update-key.pub.pem; do
	tr -d '\r' < "$ROOT/deploy/offline/updater/$file" > "$KIT/updater/$file"
done
chmod 755 "$KIT"/*.sh "$KIT"/updater/*.sh
printf '%s\n' "$VERSION" > "$KIT/VERSION"

if [ "$MODE" = update ]; then
	say "Обновление установки в $TARGET до $VERSION"
	LSR_IMAGES_LOADED=1 bash "$KIT/update.sh" "$TARGET"
	cp "$KIT/VERSION" "$TARGET/VERSION"
else
	say "Установка LSR signage $VERSION в $TARGET"
	mkdir -p "$TARGET"
	cp -R "$KIT"/. "$TARGET/"
	chmod 755 "$TARGET"
	LSR_IMAGES_LOADED=1 bash "$TARGET/install.sh"
fi
