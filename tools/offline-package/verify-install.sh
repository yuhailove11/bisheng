#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET_DIR="${YW_HARNESS_DEPLOY_DIR:-}"
if [[ -z "$TARGET_DIR" && -f "$SCRIPT_DIR/metadata/deploy-target.txt" ]]; then TARGET_DIR="$(tr -d '\r\n' < "$SCRIPT_DIR/metadata/deploy-target.txt")"; fi
TARGET_DIR="${TARGET_DIR:-/usr/local/yw_harness}"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --target-dir) [[ $# -ge 2 ]] || exit 2; TARGET_DIR="$2"; shift 2 ;;
    *) echo "未知参数：$1" >&2; exit 2 ;;
  esac
done
[[ -d "$TARGET_DIR/docker" ]] || { echo "找不到部署目录：$TARGET_DIR。请先在包根目录执行 bash install.sh" >&2; exit 1; }
if docker compose version >/dev/null 2>&1; then COMPOSE=(docker compose); elif command -v docker-compose >/dev/null 2>&1; then COMPOSE=(docker-compose); else echo '未找到 Compose' >&2; exit 1; fi
cd "$TARGET_DIR/docker"
env_value() {
  awk -F= -v key="$1" '
    $1 == key {
      value=$0
      sub(/^[^=]*=/, "", value)
      sub(/^[[:space:]]+/, "", value)
      sub(/[[:space:]]+$/, "", value)
      first=substr(value, 1, 1)
      last=substr(value, length(value), 1)
      if ((first == "\"" && last == "\"") || (first == sprintf("%c", 39) && last == sprintf("%c", 39))) {
        value=substr(value, 2, length(value)-2)
      }
      print value
      exit
    }
  ' .env
}
BACKEND_IMAGE="$(env_value BISHENG_BACKEND_IMAGE)"
[[ -n "$BACKEND_IMAGE" ]] || { echo '缺少 BISHENG_BACKEND_IMAGE，无法确认内置管理员' >&2; exit 1; }
docker image inspect "$BACKEND_IMAGE" >/dev/null 2>&1 || { echo "找不到后端镜像：$BACKEND_IMAGE" >&2; exit 1; }
docker run --rm --entrypoint sh "$BACKEND_IMAGE" -c "grep -q 'DEFAULT_ADMIN_USERNAME' /app/bisheng/common/init_data.py && grep -q 'sysadmin' /app/bisheng/common/init_data.py && grep -q 'DEFAULT_ADMIN_PASSWORD' /app/bisheng/common/init_data.py && grep -q 'ywxx@123_admin' /app/bisheng/common/init_data.py" || {
  echo '后端镜像没有内置管理员初始化代码，拒绝通过安装验证' >&2
  exit 1
}
WEB_PORT="$(env_value BISHENG_FRONTEND_PORT)"
WEB_PORT="${WEB_PORT:-3001}"
"${COMPOSE[@]}" --env-file .env config --quiet
"${COMPOSE[@]}" --env-file .env ps
curl -fsS "http://127.0.0.1:${WEB_PORT}/" >/dev/null
curl -fsS "http://127.0.0.1:${WEB_PORT}/api/v1/env" >/dev/null
echo '安装验证通过'
