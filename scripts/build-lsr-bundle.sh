#!/usr/bin/env bash
# Builds the LSR signage distribution bundle for the group's companies: one
# archive with the server images, install/update/backup scripts, every player
# and the Russian documentation. Each company installs it on its own server
# without Internet access.
#
#   scripts/build-lsr-bundle.sh --version 1.0.0 --players DIR [--docs DIR]
#       [--platform linux/amd64] [--image IMAGE]
#
# --players  a folder laid out as the bundle's players/ (android, lg-webos,
#            samsung-tizen, windows); the private repository's releases are
#            downloaded by hand with `gh release download`.
# --docs     a folder of finished documents (PDF and Markdown) for docs/.
# --image    use an already built server image instead of building one; it is
#            re-tagged tilecast/server:<version>.
# SOURCE_ARCHIVE  outside a git checkout, the `git archive` of the built
#            commit to ship in source/ (the AGPL requires the source).
#
# Needs Docker. The result is release-output/lsr-signage-<version>.tar.gz.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION=""
PLAYERS=""
DOCS=""
IMAGE=""
PLATFORM="linux/amd64"
POSTGRES_IMAGE="postgres:17-alpine"

while [ $# -gt 0 ]; do
	case "$1" in
		--version) VERSION="${2:?--version needs a value}"; shift 2 ;;
		--players) PLAYERS="${2:?--players needs a folder}"; shift 2 ;;
		--docs) DOCS="${2:?--docs needs a folder}"; shift 2 ;;
		--image) IMAGE="${2:?--image needs a value}"; shift 2 ;;
		--platform) PLATFORM="${2:?--platform needs a value}"; shift 2 ;;
		-h|--help) sed -n '2,17p' "$0"; exit 0 ;;
		*) echo "Unknown option $1" >&2; exit 1 ;;
	esac
done
[[ "$VERSION" =~ ^[A-Za-z0-9._-]+$ ]] || { echo "--version is required (letters, digits, dot, dash)." >&2; exit 1; }
[ -n "$PLAYERS" ] && [ -d "$PLAYERS" ] || { echo "--players must name a folder." >&2; exit 1; }
# The installation straight from the repository takes its version from here.
if [ "$(tr -d ' \r\n' < "$ROOT/deploy/lsr/VERSION" 2>/dev/null)" != "$VERSION" ]; then
	echo "WARNING: deploy/lsr/VERSION is not $VERSION; update it before releasing." >&2
fi

NAME="lsr-signage-$VERSION"
OUTPUT="$ROOT/release-output"
STAGE="$OUTPUT/$NAME"
rm -rf "$STAGE"
mkdir -p "$STAGE/images" "$STAGE/players" "$STAGE/docs"

if [ -n "$IMAGE" ]; then
	echo "==> Using $IMAGE as tilecast/server:$VERSION"
	docker tag "$IMAGE" "tilecast/server:$VERSION"
else
	echo "==> Building tilecast/server:$VERSION for $PLATFORM"
	docker build --platform "$PLATFORM" -f "$ROOT/deploy/docker/Dockerfile" -t "tilecast/server:$VERSION" "$ROOT"
fi
echo "==> Pulling $POSTGRES_IMAGE for $PLATFORM"
docker pull --platform "$PLATFORM" "$POSTGRES_IMAGE"
echo "==> Saving images"
docker save "tilecast/server:$VERSION" "$POSTGRES_IMAGE" | gzip > "$STAGE/images/lsr-signage-images.tar.gz"

# A Windows checkout can have CRLF line endings; Linux shells and .env
# parsing need LF, so every text file is normalized.
for file in compose.yml env.example install.sh update.sh backup.sh restore.sh cleanup.sh; do
	tr -d '\r' < "$ROOT/deploy/offline/$file" > "$STAGE/$file"
done
chmod 755 "$STAGE/install.sh" "$STAGE/update.sh" "$STAGE/backup.sh" "$STAGE/restore.sh" "$STAGE/cleanup.sh"
# The service that installs updates uploaded in Studio, and the public key it
# trusts (scripts/lsr-update-key.sh creates the pair).
mkdir -p "$STAGE/updater"
for file in install-updater.sh lsr-updater.sh; do
	tr -d '\r' < "$ROOT/deploy/offline/updater/$file" > "$STAGE/updater/$file"
	chmod 755 "$STAGE/updater/$file"
done
if [ -f "$ROOT/deploy/offline/updater/update-key.pub.pem" ]; then
	tr -d '\r' < "$ROOT/deploy/offline/updater/update-key.pub.pem" > "$STAGE/updater/update-key.pub.pem"
else
	echo "WARNING: no update-key.pub.pem, this bundle cannot enable updates from Studio." >&2
fi
printf '%s\n' "$VERSION" > "$STAGE/VERSION"

echo "==> Players from $PLAYERS"
cp -R "$PLAYERS"/. "$STAGE/players/"
if [ -n "$DOCS" ]; then
	echo "==> Documents from $DOCS"
	cp -R "$DOCS"/. "$STAGE/docs/"
fi
for file in LICENSE NOTICE.md; do
	cp "$ROOT/$file" "$STAGE/docs/$file"
done
[ -f "$ROOT/docs/lsr/README.md" ] && cp "$ROOT/docs/lsr/README.md" "$STAGE/README.md"
# AGPL: the corresponding source travels with the binaries.
mkdir -p "$STAGE/source"
if git -C "$ROOT" rev-parse HEAD >/dev/null 2>&1; then
	git -C "$ROOT" archive --format=tar.gz --prefix="lsr-signage-source-$VERSION/" -o "$STAGE/source/lsr-signage-source-$VERSION.tar.gz" HEAD
elif [ -n "${SOURCE_ARCHIVE:-}" ]; then
	cp "$SOURCE_ARCHIVE" "$STAGE/source/lsr-signage-source-$VERSION.tar.gz"
else
	echo "No git checkout and no SOURCE_ARCHIVE: the bundle must carry the source (AGPL)." >&2
	exit 1
fi

echo "==> Writing checksums"
(cd "$STAGE" && find . -type f ! -name SHA256SUMS | sed 's|^\./||' | sort | xargs -d '\n' sha256sum > SHA256SUMS)

echo "==> Packing"
tar -C "$OUTPUT" -czf "$OUTPUT/$NAME.tar.gz" "$NAME"
ls -lh "$OUTPUT/$NAME.tar.gz"
echo "Copy $NAME.tar.gz to the server, unpack it, and run sudo ./install.sh (see docs/)."
