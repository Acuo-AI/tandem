tandem_setting() {
  local current="$1" value
  case "$current" in
    TANDEM_PACKAGE_PYTHON|TANDEM_RUNTIME_CACHE|TANDEM_RUNTIME_OFFLINE|TANDEM_STUDIO_HOST|TANDEM_OWNER_NAME) ;;
    *) return 2 ;;
  esac
  value="${!current-}"
  if [[ "$value" == *[![:space:]]* ]]; then printf '%s' "$value"; fi
}

tandem_leak_gate() (
  set -eu
  local owner gate
  owner="$(tandem_setting TANDEM_OWNER_NAME)"
  test -s scripts/leak_patterns.txt
  gate="$(sed -E 's@services/[^/]+/routers/leak_patterns\.txt@scripts/leak_patterns.txt@g; s@([[:alnum:]_]+)_OWNER_NAME@TANDEM_OWNER_NAME@g' scripts/leak-gate.sh)"
  test -n "$gate"
  TANDEM_OWNER_NAME="$owner" sh -c '. /dev/stdin' scripts/leak-gate.sh <<< "$gate"
)
