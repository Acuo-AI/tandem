tandem_setting() {
  local current="$1" older value
  case "$current" in
    TANDEM_PACKAGE_PYTHON) older=VERA_PACKAGE_PYTHON ;;
    TANDEM_RUNTIME_CACHE) older=VERA_RUNTIME_CACHE ;;
    TANDEM_RUNTIME_OFFLINE) older=VERA_RUNTIME_OFFLINE ;;
    TANDEM_STUDIO_HOST) older=VERA_STUDIO_HOST ;;
    TANDEM_OWNER_NAME) older=VERA_OWNER_NAME ;;
    *) return 2 ;;
  esac
  value="${!current-}"
  if [[ "$value" != *[![:space:]]* ]]; then value="${!older-}"; fi
  if [[ "$value" == *[![:space:]]* ]]; then printf '%s' "$value"; fi
}

tandem_leak_gate() {
  local owner
  owner="$(tandem_setting TANDEM_OWNER_NAME)"
  TANDEM_OWNER_NAME="$owner" VERA_OWNER_NAME="$owner" sh scripts/leak-gate.sh
}
