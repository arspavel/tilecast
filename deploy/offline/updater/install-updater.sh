#!/usr/bin/env bash
# Включает обновление сервера из Studio: ставит службу systemd, которая
# принимает загруженное в Studio обновление, проверяет подпись и запускает
# update.sh. install.sh и update.sh вызывают этот скрипт сами; вручную:
#
#   sudo ./updater/install-updater.sh <папка установки>
#
# Выключить обновление из Studio:
#
#   sudo systemctl disable --now lsr-signage-update.path
#
# Коды выхода: 0 — включено, 3 — на этом сервере не включить (причина выведена).
set -euo pipefail

SOURCE="$(cd "$(dirname "$0")" && pwd)"
TARGET="$(cd "${1:?Укажите папку установки (где compose.yml и .env)}" && pwd)"
UNIT="${LSR_UPDATER_UNIT:-lsr-signage-update}"
skip() {
	printf 'Обновление из Studio не включено: %s\n' "$1" >&2
	exit 3
}

[ "$(id -u)" = 0 ] || skip "нужны права администратора: sudo $0 $TARGET"
command -v systemctl >/dev/null && [ -d /run/systemd/system ] || skip "на сервере нет systemd."

# Раз в сутки удаляются старые копии backup.sh и старые комплекты обновлений.
# Служба запускает свою копию cleanup.sh, а не файл из папки пользователя.
if [ -f "$SOURCE/../cleanup.sh" ] && [ -f "$TARGET/.env" ]; then
	CLEAN="${UNIT%-update}-cleanup"
	install -d -m 755 -o root -g root /usr/local/lib/lsr-signage
	tr -d '\r' < "$SOURCE/../cleanup.sh" > "/usr/local/lib/lsr-signage/$CLEAN.sh.new"
	chmod 755 "/usr/local/lib/lsr-signage/$CLEAN.sh.new"
	mv -f "/usr/local/lib/lsr-signage/$CLEAN.sh.new" "/usr/local/lib/lsr-signage/$CLEAN.sh"
	cat > "/etc/systemd/system/$CLEAN.service" <<EOF
[Unit]
Description=Удаление старых резервных копий LSR signage

[Service]
Type=oneshot
ExecStart=/usr/local/lib/lsr-signage/$CLEAN.sh "${TARGET//%/%%}"
EOF
	cat > "/etc/systemd/system/$CLEAN.timer" <<EOF
[Unit]
Description=Ежедневное удаление старых резервных копий LSR signage

[Timer]
OnCalendar=daily
RandomizedDelaySec=1h
Persistent=true

[Install]
WantedBy=timers.target
EOF
	systemctl daemon-reload
	systemctl enable --quiet --now "$CLEAN.timer"
	printf 'Старые резервные копии удаляются раз в сутки (служба %s).\n' "$CLEAN.timer"
fi

command -v openssl >/dev/null || skip "не установлен openssl."
command -v flock >/dev/null || skip "нет программы flock (пакет util-linux)."
[ -f "$SOURCE/update-key.pub.pem" ] || skip "в комплекте нет ключа проверки обновлений."
cd "$TARGET"
[ -f compose.yml ] && [ -f .env ] || skip "в $TARGET нет compose.yml и .env."
grep -q './system-update:/system-update' compose.yml || skip "compose.yml этой установки не поддерживает обновление из Studio."

PROJECT="$(docker compose config 2>/dev/null | sed -n 's/^name: //p' | head -1)"
[ -n "$PROJECT" ] || skip "не удалось определить проект Docker Compose."
# Пользователь, от которого работает сервер в контейнере: он кладёт файлы в inbox.
OWNER="$(docker compose exec -T server sh -c 'echo "$(id -u):$(id -g)"' | tr -d '\r')"
[[ "$OWNER" =~ ^[0-9]+:[0-9]+$ ]] || skip "сервер не запущен."

SPOOL="$TARGET/system-update"
install -d -m 755 -o root -g root "$SPOOL" "$SPOOL/status" /usr/local/lib/lsr-signage /etc/lsr-signage
install -d -m 750 "$SPOOL/inbox"
chown "$OWNER" "$SPOOL/inbox"

# Замена через mv: этот скрипт может выполняться из самой службы обновления.
SCRIPT="/usr/local/lib/lsr-signage/$UNIT.sh"
CONF="/etc/lsr-signage/$UNIT.conf"
KEY="/etc/lsr-signage/$UNIT.pub.pem"
tr -d '\r' < "$SOURCE/lsr-updater.sh" > "$SCRIPT.new"
chmod 755 "$SCRIPT.new"
mv -f "$SCRIPT.new" "$SCRIPT"
install -m 644 "$SOURCE/update-key.pub.pem" "$KEY"
install -m 644 "$SOURCE/update-key.pub.pem" "$SPOOL/status/update-key.pub.pem"
{
	printf 'INSTALL_DIR=%q\n' "$TARGET"
	printf 'PROJECT=%q\n' "$PROJECT"
	printf 'KEY=%q\n' "$KEY"
	printf 'WORK=%q\n' "/var/lib/$UNIT"
} > "$CONF"
chmod 644 "$CONF"

cat > "/etc/systemd/system/$UNIT.service" <<EOF
[Unit]
Description=Установка обновления LSR signage, загруженного в Studio
After=docker.service
Requires=docker.service

[Service]
Type=oneshot
Environment=HOME=/root
Environment=LSR_UPDATER_UNIT=$UNIT
ExecStart=$SCRIPT $CONF
TimeoutStartSec=infinity
EOF
cat > "/etc/systemd/system/$UNIT.path" <<EOF
[Unit]
Description=Ожидание обновления LSR signage из Studio

[Path]
PathExists=${SPOOL//%/%%}/inbox/request.json
Unit=$UNIT.service

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable --quiet --now "$UNIT.path"

printf '{\n  "protocol": 1,\n  "installedAt": "%s"\n}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$SPOOL/status/updater.json"
chmod 644 "$SPOOL/status/updater.json"
printf 'Обновление из Studio включено (служба %s).\n' "$UNIT.path"
