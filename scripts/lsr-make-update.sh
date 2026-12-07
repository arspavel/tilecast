#!/usr/bin/env bash
# Turns a built bundle into a signed update file that an Owner uploads in
# Studio (Settings > System).
#
#   scripts/lsr-make-update.sh BUNDLE.tar.gz [--notes FILE] [--key PRIVATE_KEY]
#       [--public PUBLIC_KEY] [--output FILE]
#
# --notes  a text file, one change per line, shown in Studio before installing.
#
# The result is BUNDLE's name with the extension .lsrupdate: a tar archive of
# manifest.json, its signature and the bundle itself.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
KEY="$HOME/.lsr-signing/update-key.pem"
PUBLIC="$ROOT/deploy/offline/updater/update-key.pub.pem"
BUNDLE=""
NOTES=""
OUTPUT=""
while [ $# -gt 0 ]; do
	case "$1" in
		--notes) NOTES="${2:?--notes needs a file}"; shift 2 ;;
		--key) KEY="${2:?--key needs a file}"; shift 2 ;;
		--public) PUBLIC="${2:?--public needs a file}"; shift 2 ;;
		--output) OUTPUT="${2:?--output needs a file}"; shift 2 ;;
		-h | --help) sed -n '2,12p' "$0"; exit 0 ;;
		-*) echo "Unknown option $1" >&2; exit 1 ;;
		*) BUNDLE="$1"; shift ;;
	esac
done
[ -f "$BUNDLE" ] || { echo "Name the bundle .tar.gz to sign." >&2; exit 1; }
[ -f "$KEY" ] || { echo "No private key at $KEY (see scripts/lsr-update-key.sh)." >&2; exit 1; }
[ -f "$PUBLIC" ] || { echo "No public key at $PUBLIC." >&2; exit 1; }

VERSION="$(tar -xzOf "$BUNDLE" --wildcards 'lsr-signage-*/VERSION' | tr -d ' \r\n')"
[[ "$VERSION" =~ ^[0-9]+(\.[0-9]+)*([.-][A-Za-z0-9]+)*$ ]] || { echo "The bundle has no usable VERSION: '$VERSION'." >&2; exit 1; }
OUTPUT="${OUTPUT:-${BUNDLE%.tar.gz}.lsrupdate}"
[ ! -e "$OUTPUT" ] || { echo "$OUTPUT already exists; it is not overwritten." >&2; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cp "$BUNDLE" "$WORK/bundle.tar.gz"
{
	printf '{\n'
	printf '  "product": "lsr-signage",\n'
	printf '  "format": 1,\n'
	printf '  "version": "%s",\n' "$VERSION"
	printf '  "bundleSha256": "%s",\n' "$(sha256sum "$WORK/bundle.tar.gz" | cut -d' ' -f1)"
	printf '  "bundleBytes": %s,\n' "$(stat -c %s "$WORK/bundle.tar.gz")"
	printf '  "createdAt": "%s",\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
	printf '  "notes": ['
	if [ -n "$NOTES" ]; then
		separator=""
		while IFS= read -r line || [ -n "$line" ]; do
			line="$(printf '%s' "$line" | tr -d '\000-\037' | sed 's/\\/\\\\/g; s/"/\\"/g')"
			[ -n "$line" ] || continue
			printf '%s\n    "%s"' "$separator" "$line"
			separator=","
		done < "$NOTES"
	fi
	printf '\n  ]\n}\n'
} > "$WORK/manifest.json"
openssl dgst -sha256 -sign "$KEY" -out "$WORK/manifest.sig" "$WORK/manifest.json"
openssl dgst -sha256 -verify "$PUBLIC" -signature "$WORK/manifest.sig" "$WORK/manifest.json" >/dev/null ||
	{ echo "The private key does not match $PUBLIC." >&2; exit 1; }
tar --format=ustar --owner=0 --group=0 -C "$WORK" -cf "$OUTPUT" manifest.json manifest.sig bundle.tar.gz
echo "Update $VERSION: $OUTPUT"
sha256sum "$OUTPUT" | cut -d' ' -f1
