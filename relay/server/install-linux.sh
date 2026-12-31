#!/usr/bin/env bash
# Invoked inside the private SSH staging directory by deploy-ssh.sh.
set -euo pipefail
umask 077
[[ $(uname -s) == Linux && $EUID == 0 && -f server.mjs ]] || exit 64
root=/opt/jarvis-relay
install -d -m 0755 "$root"
install -d -m 0700 "$root/private"
command -v curl >/dev/null || { echo 'Install curl on the VPS first.' >&2; exit 69; }

if [[ -f $root/.env ]]; then
  cp "$root/.env" config
else
  printf 'APNS_MODE=queue\n' > config
fi
# Preserve credentials on upgrades unless the caller explicitly sets them.
if [[ -s settings ]]; then
  while IFS= read -r entry; do
    key=${entry%%=*}
    case "$key" in
      RELAY_DOMAIN|RELAY_ACCESS_TOKEN|APNS_MODE|APNS_KEY_ID|APNS_TEAM_ID|APNS_BUNDLE_ID|APNS_KEY_PATH|APNS_KEY_PEM) ;;
      *) exit 64 ;;
    esac
    sed -i "/^$key=/d" config
    printf '%s\n' "$entry" >> config
  done < settings
fi
# Never source a dotenv file. Restrict the format to ordinary, unquoted key=value lines.
for pair in 'RELAY_DOMAIN domain' 'RELAY_ACCESS_TOKEN access-token'; do
  key=${pair% *}
  file=${pair#* }
  if [[ -f $file ]]; then
    sed -i "/^$key=/d" config
    printf '%s=%s\n' "$key" "$(<"$file")" >> config
  fi
done
if grep -qE '[[:cntrl:]]|[$`]' config; then
  echo 'Use plain, unquoted .env settings without interpolation.' >&2
  exit 64
fi
domain=$(sed -n 's/^RELAY_DOMAIN=//p' config)
if [[ -n $domain && ! $domain =~ ^[A-Za-z0-9][A-Za-z0-9.-]*[A-Za-z0-9]$ ]]; then
  echo 'Invalid RELAY_DOMAIN' >&2
  exit 64
fi
if [[ -f AuthKey.p8 ]]; then
  install -m 0600 AuthKey.p8 "$root/private/AuthKey.p8"
  sed -i '/^APNS_KEY_PEM=/d; /^APNS_KEY_PATH=/d' config
fi
if grep -qx 'APNS_MODE=apns' config && ! grep -qE '^APNS_KEY_(PEM|PATH)=.+' config && [[ ! -s $root/private/AuthKey.p8 ]]; then
  echo 'APNs requires secrets/AuthKey.p8 with --with-key, APNS_KEY_PEM or an existing remote key.' >&2
  exit 64
fi

systemd=no
docker_ok=no
if [[ -d /run/systemd/system ]] && command -v systemctl >/dev/null; then systemd=yes; fi
if command -v docker >/dev/null && docker info >/dev/null 2>&1; then docker_ok=yes; fi
if [[ -f $root/backend ]]; then
  backend=$(<"$root/backend")
elif [[ -n $domain && $docker_ok == yes ]] && docker compose version >/dev/null 2>&1; then
  backend=compose
elif [[ $systemd == yes ]]; then
  backend=systemd
elif [[ $docker_ok == yes && -z $domain ]]; then
  backend=docker
else
  echo 'Use a systemd VPS or install Docker Engine with Docker Compose.' >&2
  exit 69
fi
if [[ $backend == compose && -z $domain ]] || [[ $backend == docker && -n $domain ]]; then
  echo 'The existing installation uses a different TLS configuration. Preserve its domain or migrate it explicitly.' >&2
  exit 64
fi

download() {
  local url=$1 checksum=$2 file=$3
  curl --proto '=https' --proto-redir '=https' --max-time 150 -fsSL "$url" -o "$file"
  printf '%s  %s\n' "$checksum" "$file" | sha256sum -c - >/dev/null
}

install_binary() {
  local name=$1
  install -m 0755 "$name" "$root/$name.new"
  mv -Tf "$root/$name.new" "$root/$name"
}

prepare_systemd() {
  local machine arch hash binary
  machine=$(uname -m)
  if command -v node >/dev/null && node -e 'process.exit(Number(process.versions.node.split(".")[0]) >= 20 ? 0 : 1)'; then
    binary=$(command -v node)
    install -m 0755 "$binary" ./node
  else
    # Pinned official binaries live only under /opt/jarvis-relay.
    case "$machine" in
      x86_64) arch=x64; hash=d97f6cf3dcda8aac8401ffc168b0e6b6debb387a10816752e40e4bc88de33fa2 ;;
      aarch64|arm64) arch=arm64; hash=2c80687029b236cb3db838be270e061391b6cee0bf32ac9aa303a3f15c405152 ;;
      *) echo 'Install Node.js 20+ for this architecture first.' >&2; exit 69 ;;
    esac
    download "https://nodejs.org/dist/v22.24.0/node-v22.24.0-linux-$arch.tar.xz" "$hash" node.tar.xz
    tar -xJf node.tar.xz --strip-components=2 "node-v22.24.0-linux-$arch/bin/node"
  fi
  ./node --check server.mjs
  install_binary node
  if [[ -n $domain ]]; then
    if command -v caddy >/dev/null; then
      install -m 0755 "$(command -v caddy)" ./caddy
    else
      case "$machine" in
        x86_64) arch=amd64; hash=5b8cb7faf8726a2028ad96a66e54e6e81e8f361bc6175e5d22bbd997cc5177fb ;;
        aarch64|arm64) arch=arm64; hash=5e377cff994fc9362a6fcf695c53f226cfca3a3ef85bd3a3687cf252d6310165 ;;
        *) echo 'Install Caddy 2 for this architecture first.' >&2; exit 69 ;;
      esac
      download "https://github.com/caddyserver/caddy/releases/download/v2.11.9/caddy_2.11.9_linux_$arch.tar.gz" "$hash" caddy.tar.gz
      tar -xzf caddy.tar.gz caddy
    fi
    RELAY_DOMAIN=$domain RELAY_UPSTREAM=127.0.0.1:8787 ./caddy validate --config Caddyfile --adapter caddyfile >/dev/null 2>&1
    install_binary caddy
  fi
}

if [[ $backend == systemd ]]; then prepare_systemd; fi
install -m 0644 ./*.mjs Dockerfile Caddyfile .dockerignore docker-compose.yml "$root/"
install -m 0600 config "$root/.env"
if [[ $backend == systemd ]]; then
  install -m 0644 jarvis-relay.service /etc/systemd/system/
  if [[ -s $root/private/AuthKey.p8 ]]; then
    install -d -m 0755 /etc/systemd/system/jarvis-relay.service.d
    printf '%s\n' '[Service]' "LoadCredential=AuthKey.p8:$root/private/AuthKey.p8" \
      'Environment=APNS_KEY_PATH=%d/AuthKey.p8' > /etc/systemd/system/jarvis-relay.service.d/key.conf
  fi
  if [[ -n $domain ]]; then
    printf 'RELAY_DOMAIN=%s\n' "$domain" > "$root/domain.env"
    install -m 0644 jarvis-relay-https.service /etc/systemd/system/
  fi
  systemctl daemon-reload
  systemctl enable jarvis-relay.service
  systemctl restart jarvis-relay.service
  if [[ -n $domain ]]; then
    systemctl enable jarvis-relay-https.service
    systemctl restart jarvis-relay-https.service
  elif systemctl is-active --quiet jarvis-relay-https.service; then
    systemctl disable --now jarvis-relay-https.service
  fi
else
  cd "$root"
  install -d -m 0700 -o 1000 secrets
  if [[ -s private/AuthKey.p8 ]]; then install -m 0400 -o 1000 private/AuthKey.p8 secrets/AuthKey.p8; fi
  if [[ $backend == compose ]]; then
    docker compose up -d --build
  else
    docker build -t jarvis-relay:local .
    if [[ $(docker inspect -f '{{ index .Config.Labels "jarvis.managed" }}' jarvis-relay-loopback 2>/dev/null || true) == yes ]]; then
      docker rm -f jarvis-relay-loopback >/dev/null
    fi
    docker run -d --restart unless-stopped --name jarvis-relay-loopback --label jarvis.managed=yes \
      --env-file .env -e APNS_KEY_PATH=/run/secrets/AuthKey.p8 -v "$root/secrets:/run/secrets:ro" \
      -p 127.0.0.1:8787:8787 jarvis-relay:local >/dev/null
  fi
fi
printf '%s\n' "$backend" > "$root/backend"
url=http://127.0.0.1:8787
if [[ -n $domain ]]; then url="https://$domain"; fi
for ((attempt=0; attempt<30; attempt++)); do
  if curl -fs --max-time 3 "$url/health" | grep '"service":"jarvis-relay"' >/dev/null; then
    printf 'MemoraX Work Relay ready (%s) %s\n' "$backend" "$url"
    exit 0
  fi
  sleep 2
done
echo 'Service installed but health check failed. Verify DNS, ports 80/443, and service status.' >&2
exit 1
