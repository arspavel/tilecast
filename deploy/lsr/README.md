# LSR signage: установка из GitHub через Docker

Ставит сразу текущую версию — номер в файле [VERSION](VERSION). Промежуточные
обновления не нужны.

## Что понадобится

- Сервер Linux x86_64 с systemd: 2 ядра, 4 ГБ памяти, от 20 ГБ под медиа.
- Docker Engine 24 или новее, плагин `docker compose`, `git`, `openssl`.
- Доступ в интернет на время установки.
- Свободный порт 8080.
- Токен GitHub с правами `repo` и `read:packages` (репозиторий закрытый):
  GitHub → Settings → Developer settings → Personal access tokens →
  Tokens (classic). Токен никому не передавайте и не сохраняйте в файлах
  комплекта.

## Установка

```bash
sudo docker login ghcr.io -u <логин GitHub>        # пароль — токен
git clone --depth 1 https://github.com/arspavel/tilecast.git
cd tilecast
sudo ./deploy/lsr/install.sh
```

`git clone` тоже спросит логин и токен. Скрипт покажет адрес Studio, например
`http://10.0.5.20:8080`. Откройте его и создайте организацию и владельца.
Сразу задайте часовой пояс: **Настройки → Общие**.

Без `docker login` скрипт соберёт образ сервера из исходников на этом сервере:
это дольше (5–15 минут), но токен для реестра не нужен.

Установка окажется в `/opt/lsr-signage` (другую папку можно указать после
имени скрипта). Там же `.env` с паролем базы и настройками и резервные копии —
эту папку не удаляйте.

После установки сервер по умолчанию не обращается в интернет
(`TILECAST_OFFLINE=true` в `.env`).

## Обновление

Любым из способов:

- из Studio: **Настройки → Система → Обновление системы**, файл
  `lsr-signage-<версия>.lsrupdate` — из раздела Releases или от того, кто
  выпускает версию;
- из репозитория:

  ```bash
  cd tilecast
  git pull
  sudo ./deploy/lsr/install.sh
  ```

Перед обновлением делается резервная копия базы и медиа.

## Сервер без интернета

Возьмите архив комплекта `lsr-signage-<версия>.tar.gz` — из раздела
[Releases](https://github.com/arspavel/tilecast/releases) (выпуски
«LSR signage …») или у того, кто выпускает версию, — перенесите на сервер и
выполните:

```bash
tar -xzf lsr-signage-<версия>.tar.gz
cd lsr-signage-<версия>
sudo ./install.sh
```

В архиве есть и плееры для экранов, и инструкции.

## Экраны

Плееры LG и Samsung открываются по ссылке `<адрес сервера>/webos/`, пакет IPK
для панелей LG сервер отдаёт сам. Android и Windows — из архива комплекта или
из выпусков плееров в Releases. Подробно:
[Подключение экранов](../../docs/lsr/02-podklyuchenie-ekranov.md).

## Для того, кто выпускает версию

1. Поменять номер в `deploy/lsr/VERSION`, закоммитить, отправить.
2. Отправить тег `lsr-v<версия>`: GitHub соберёт образ
   `ghcr.io/arspavel/lsr-signage:<версия>` и проверит установку на чистом
   сервере (workflow «LSR signage image»).
3. Собрать комплект (`scripts/build-lsr-bundle.sh`), подписать обновление
   (`scripts/lsr-make-update.sh`) и приложить файлы к выпуску тега.
