#!/usr/bin/env bash
# Shared deployment helpers. Only this checked-in file is sourced, never .env.

# Credentials stay outside the code tree. Tests may redefine this function.
credential_store_path() {
  local configured
  configured="$(env_get "${ENV_FILE:-${SCRIPT_DIR}/.env}" BISHENG_CREDENTIAL_STORE 2>/dev/null || true)"
  if [[ -n $configured ]]; then
    configured=$(credential_normalize_path "$configured")
    case "$configured" in
      /*) printf '%s\n' "${configured%/}" ;;
      *) printf '%s\n' "${SCRIPT_DIR}/${configured%/}" ;;
    esac
    return
  fi
  case "$(uname -s 2>/dev/null || true)" in
    MINGW*|MSYS*|CYGWIN*) printf '%s\n' "${SCRIPT_DIR}/.credential-security" ;;
    *) printf '%s\n' /opt/bisheng/.credential-security ;;
  esac
}

credential_normalize_path() {
  local value=${1:-}
  if [[ $value =~ ^[A-Za-z]:[\\/] ]] && command -v cygpath >/dev/null 2>&1; then
    cygpath -u "$value"
  else
    printf '%s\n' "$value"
  fi
}

deployment_resolve_path() {
  local value=${1:-.} base=${2:-$SCRIPT_DIR}
  value=$(credential_normalize_path "$value")
  case "$value" in
    /*) printf '%s\n' "$value" ;;
    *) printf '%s/%s\n' "$base" "$value" ;;
  esac
}

deployment_env_path() {
  local value
  value=$(credential_normalize_path "${1:-}")
  case "$(uname -s 2>/dev/null || true)" in
    MINGW*|MSYS*|CYGWIN*) cygpath -m "$value" ;;
    *) printf '%s\n' "$value" ;;
  esac
}

env_get() { awk -v MODE=get -v KEY="$2" -f "${SCRIPT_DIR}/lib/env.awk" "$1"; }

env_set() {
  local file="$1" key="$2" value="$3" temporary
  case "$value" in
    *$'\n'*|*$'\r'*) die "配置项不能包含换行：${key}" ;;
  esac
  temporary="$(mktemp "${file}.XXXXXX")"
  if BISHENG_ENV_VALUE="$value" awk -v MODE=set -v KEY="$key" \
      -f "${SCRIPT_DIR}/lib/env.awk" "$file" > "$temporary"; then
    chmod 600 "$temporary"
    mv "$temporary" "$file"
  else
    rm -f "$temporary"
    die "无法更新配置项：${key}"
  fi
}

set_gateway_profile() {
  set_optional_profile "$1" "$2" gateway
}

set_optional_profile() {
  local profiles="$1" enabled="$2" profile="$3"
  awk -v profiles="$profiles" -v enabled="$enabled" -v profile="$profile" 'BEGIN {
    count = split(profiles, items, /[[:space:],]+/)
    for (i = 1; i <= count; i++) {
      item = items[i]
      if (item != "" && item != profile && !seen[item]++) result = result (result ? "," : "") item
    }
    if (enabled == "true") result = result (result ? "," : "") profile
    printf "%s", result
  }'
}
