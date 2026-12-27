#!/usr/bin/env bash
# Usage: ./deploy-ssh.sh user@host [relay.example.org] [--with-key]
# Also suitable for Process / NSTask. Host verification follows the user's SSH config.
set -euo pipefail
umask 077
export COPYFILE_DISABLE=1
cd "$(dirname "$0")"
target=${1:-}
domain=${RELAY_DOMAIN:-}
with_key=no
if ! [[ $target =~ ^([[:alnum:]_.-]+@)?[[:alnum:]][[:alnum:]._-]*$ && $target != -* ]]; then
  echo 'Usage: deploy-ssh.sh user@host [relay.example.org] [--with-key]' >&2
  exit 64
fi
shift
for arg in "$@"; do
  case "$arg" in
    --with-key) with_key=yes ;;
    -*) echo 'Unknown option' >&2; exit 64 ;;
    *) domain=$arg ;;
  esac
done
if [[ -n $domain && ! $domain =~ ^[A-Za-z0-9][A-Za-z0-9.-]*[A-Za-z0-9]$ ]]; then
  echo 'Expected a DNS name without scheme, port or path.' >&2
  exit 64
fi
ssh_opts=(-T -o ConnectTimeout=15)
if [[ -n ${SSH_PORT:-} ]]; then
  [[ $SSH_PORT =~ ^[0-9]{1,5}$ ]] || exit 64
  ssh_opts+=(-p "$SSH_PORT")
fi

stage=$(mktemp -d)
trap 'rm -rf -- "$stage"' EXIT
cp ./*.mjs Dockerfile Caddyfile docker-compose.yml .dockerignore install-linux.sh \
  jarvis-relay.service jarvis-relay-https.service "$stage/"
# Only relay settings are transported. No shell eval, no credentials in argv.
if [[ -f .env ]]; then
  grep -E '^(RELAY_DOMAIN|RELAY_ACCESS_TOKEN|APNS_MODE|APNS_KEY_ID|APNS_TEAM_ID|APNS_BUNDLE_ID|APNS_KEY_PATH|APNS_KEY_PEM)=' .env > "$stage/settings" || true
fi
if [[ -n $domain ]]; then
  printf '%s\n' "$domain" > "$stage/domain"
fi
if [[ ${RELAY_ACCESS_TOKEN+x} == x ]]; then
  [[ $RELAY_ACCESS_TOKEN =~ ^[A-Za-z0-9._~+/=-]*$ ]] || { echo 'Use a URL-safe token.' >&2; exit 64; }
  printf '%s\n' "$RELAY_ACCESS_TOKEN" > "$stage/access-token"
fi
if [[ $with_key == yes ]]; then
  [[ -f secrets/AuthKey.p8 ]] || { echo 'Missing secrets/AuthKey.p8' >&2; exit 66; }
  cp secrets/AuthKey.p8 "$stage/AuthKey.p8"
fi
tar -C "$stage" -czf - . | ssh "${ssh_opts[@]}" -- "$target" '
  set -eu
  umask 077
  incoming=$(mktemp -d)
  trap '\''rm -rf -- "$incoming"'\'' EXIT
  tar -xzf - -C "$incoming"
  cd "$incoming"
  if [ "$(id -u)" = 0 ]; then
    bash ./install-linux.sh
  else
    sudo -n bash ./install-linux.sh
  fi
'
