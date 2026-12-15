#!/usr/bin/env bash
set -euo pipefail

APP_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$APP_ROOT"
source "$APP_ROOT/../../scripts/settings-environment.sh"

"$APP_ROOT/../../scripts/check-copy.sh"
"$APP_ROOT/scripts/package.sh"

APP="$APP_ROOT/build/Tandem.app"
VERSION="$(cat "$APP_ROOT/../../VERSION" | tr -d '[:space:]')"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/tandem-deploy.XXXXXXXX")"
trap 'rm -rf "$WORK"' EXIT
xcrun swiftc -swift-version 6 -target "$(uname -m)-apple-macosx26.0" "$APP_ROOT/Sources/Tandem/SafeAppReplacement.swift" \
  "$APP_ROOT/scripts/app-replacement/main.swift" -o "$WORK/app-replacement"

printf '%s\n' '==> Installing Tandem and keeping a rollback copy'
RECEIPT="$("$WORK/app-replacement" "$APP" /Applications/Tandem.app "$VERSION" --first-install)"
printf '%s\n' "$RECEIPT"
tandem_running() { osascript -e 'application id "app.tandem.mac" is running' 2>/dev/null; }
if [ "$(tandem_running)" = true ]; then
  osascript -e 'tell application id "app.tandem.mac" to quit' >/dev/null 2>&1 || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    [ "$(tandem_running)" = true ] || break
    sleep 1
  done
  if [ "$(tandem_running)" != false ]; then
    printf '%s\n' '    Tandem installed. Quit the running app and open /Applications/Tandem.app.' >&2
    exit 1
  fi
  open /Applications/Tandem.app
  printf '%s\n' '    relaunched Tandem from /Applications/Tandem.app'
fi

HOST="$(tandem_setting TANDEM_STUDIO_HOST)"
if [ -z "$HOST" ]; then
  printf '%s\n' '==> Remote: TANDEM_STUDIO_HOST not set. Skipping remote deploy.'
  exit 0
fi
if ! ssh -o ConnectTimeout=5 -o BatchMode=yes -- "$HOST" true 2>/dev/null; then
  printf '==> Remote (%s) unreachable. Skipping remote deploy.\n' "$HOST"
  exit 0
fi

/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP" "$WORK/Tandem.app.zip"
REMOTE="$(ssh -- "$HOST" '/usr/bin/mktemp -d /tmp/tandem-deploy.XXXXXXXX')"
if [[ ! "$REMOTE" =~ ^/tmp/tandem-deploy\.[a-zA-Z0-9]+$ ]]; then
  printf '%s\n' 'Remote staging directory is invalid' >&2
  exit 1
fi
scp -q -- "$WORK/Tandem.app.zip" "$WORK/app-replacement" "$HOST:$REMOTE/"
ssh -- "$HOST" /bin/sh -s -- "$REMOTE" "$VERSION" <<'REMOTE_SCRIPT'
set -eu
work="$1"
version="$2"
trap 'rm -rf "$work"' EXIT
/usr/bin/ditto -x -k "$work/Tandem.app.zip" "$work"
/bin/chmod 700 "$work/app-replacement"
receipt="$("$work/app-replacement" "$work/Tandem.app" /Applications/Tandem.app "$version" --first-install)"
printf '%s\n' "$receipt"
REMOTE_SCRIPT
printf '    deployed to %s:/Applications/Tandem.app\n' "$HOST"
