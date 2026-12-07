#!/usr/bin/env bash
# Creates the key pair that signs updates installed from Studio. Run once, on
# the machine that releases updates.
#
#   scripts/lsr-update-key.sh [PRIVATE_KEY]
#
# The private key (default ~/.lsr-signing/update-key.pem) never goes into the
# repository or a bundle. Keep a copy of it somewhere safe: servers accept only
# updates signed with it. The public half is written into the repository and
# travels with every bundle.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
KEY="${1:-$HOME/.lsr-signing/update-key.pem}"
PUBLIC="$ROOT/deploy/offline/updater/update-key.pub.pem"

[ ! -e "$KEY" ] || { echo "$KEY already exists; it is not replaced." >&2; exit 1; }
mkdir -p "$(dirname "$KEY")"
(umask 077 && openssl ecparam -name prime256v1 -genkey -noout -out "$KEY")
openssl ec -in "$KEY" -pubout -out "$PUBLIC" 2>/dev/null
echo "Private key: $KEY (keep a copy; do not share it)"
echo "Public key:  $PUBLIC (commit it)"
