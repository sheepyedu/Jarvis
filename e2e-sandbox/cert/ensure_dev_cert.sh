#!/bin/bash
# All diagnostics go to stderr so callers can pass stdout directly to codesign.
set -uo pipefail
umask 077
name='Jarvis Sandbox Dev'
login="$HOME/Library/Keychains/login.keychain-db"
case "${JARVIS_SANDBOX_SIGNING:-auto}" in
    adhoc) echo '-'; exit 0 ;;
    auto) ;;
    *) echo 'Expected JARVIS_SANDBOX_SIGNING=auto or adhoc.' >&2; exit 64 ;;
esac
case "${1:-}" in
    ''|--print-identity) ;;
    *) echo "Usage: $0 [--print-identity]" >&2; exit 64 ;;
esac

# security can wait indefinitely for an authorization dialog in a GUI session.
security_bounded() {
    /usr/bin/python3 -B -c '
import subprocess, sys
try:
    sys.exit(subprocess.run(["/usr/bin/security", *sys.argv[1:]],
                            stdin=subprocess.DEVNULL, timeout=10).returncode)
except subprocess.TimeoutExpired:
    sys.exit(124)
' "$@"
}

valid_identity() {
    security_bounded find-identity -v -p codesigning 2>/dev/null | grep -F "\"$name\"" >/dev/null
}

fallback() {
    echo "Jarvis Sandbox: $1 Using ad-hoc signing (-)." >&2
    echo '-'
    exit 0
}

if valid_identity; then printf '%s\n' "$name"; exit 0; fi
# Build and test are read-only with respect to the login keychain.
[[ "${1:-}" != --print-identity ]] || fallback 'No trusted sandbox development identity.'
[[ -f "$login" ]] || fallback 'Login keychain unavailable.'
instruction="In Keychain Access, set login → $name → Trust → Code Signing to Always Trust, then rebuild."
# Never duplicate the key or automatically trust an unrelated existing certificate.
if security_bounded find-certificate -c "$name" "$login" >/dev/null 2>&1; then
    fallback "$instruction"
fi

tmp=$(mktemp -d "${TMPDIR:-/tmp}/jarvis-sign.XXXXXXXX") || fallback 'Cannot create private temporary directory.'
trap 'rm -rf -- "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
printf '%s\n' '[req]' 'prompt=no' 'distinguished_name=subject' 'x509_extensions=extensions' \
    '[subject]' "CN=$name" '[extensions]' 'basicConstraints=critical,CA:FALSE' \
    'keyUsage=critical,digitalSignature' 'extendedKeyUsage=codeSigning' >"$tmp/request.cnf"
# The system LibreSSL produces a PKCS#12 format accepted by the login keychain.
/usr/bin/openssl req -new -x509 -newkey rsa:2048 -nodes -sha256 -days 3650 \
    -config "$tmp/request.cnf" -keyout "$tmp/dev.key" -out "$tmp/dev.crt" 2>/dev/null \
    || fallback 'Certificate generation failed.'
password=$(/usr/bin/openssl rand -hex 24) || fallback 'Cannot generate import password.'
printf '%s\n' "$password" | /usr/bin/openssl pkcs12 -export -name "$name" -inkey "$tmp/dev.key" \
    -in "$tmp/dev.crt" -out "$tmp/dev.p12" -passout stdin || fallback 'PKCS#12 export failed.'
security_bounded import "$tmp/dev.p12" -k "$login" -f pkcs12 -P "$password" -T /usr/bin/codesign \
    >/dev/null 2>&1 || fallback 'Unlock the login keychain and rerun ensure_dev_cert.sh.'
unset password
rm -f "$tmp/dev.key" "$tmp/dev.p12"
valid_identity || fallback "$instruction"
printf '%s\n' "$name"
