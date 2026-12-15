#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
fixture_home=$(mktemp -d "${TMPDIR:-/tmp}/tandem-mcp-check.XXXXXX")
trap 'rm -rf "$fixture_home"' EXIT
mkdir -p "$fixture_home/.tandem" "$fixture_home/tmp"
CFFIXED_USER_HOME="$fixture_home" TANDEM_CONFIG_DIR="$fixture_home/.tandem" TMPDIR="$fixture_home/tmp" "$root/.build/debug/Tandem" --mcp-selftest --repo "$(CDPATH= cd -- "$root/../.." && pwd)" --python "$(command -v python)" --node "$(command -v node)" --root "$fixture_home/runtime" --port 0
