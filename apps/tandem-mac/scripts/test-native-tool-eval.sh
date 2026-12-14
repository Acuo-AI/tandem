#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
fixture_home=$(mktemp -d "${TMPDIR:-/tmp}/tool-eval-check.XXXXXX")
trap 'rm -rf "$fixture_home"' EXIT
mkdir -p "$fixture_home/.tandem" "$fixture_home/tmp"
CFFIXED_USER_HOME="$fixture_home" TANDEM_CONFIG_DIR="$fixture_home/.tandem" TMPDIR="$fixture_home/tmp" "$root/.build/debug/Tandem" --tool-eval-selftest
