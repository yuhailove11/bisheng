#!/usr/bin/env bash
set -euo pipefail
umask 077

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PACKAGE_ROOT="$SCRIPT_DIR"
TARGET_DIR="${YW_HARNESS_DEPLOY_DIR:-}"
if [[ -z "$TARGET_DIR" && -f "$SCRIPT_DIR/metadata/deploy-target.txt" ]]; then TARGET_DIR="$(tr -d '\r\n' < "$SCRIPT_DIR/metadata/deploy-target.txt")"; fi
TARGET_DIR="${TARGET_DIR:-/usr/local/yw_harness}"
LOG_DIR="$TARGET_DIR/logs/package"
SERVICES=""
STORE_ID=""
OPERATOR_ID=""

die() { printf '离线升级失败：%s\n' "$*" >&2; exit 1; }
require_command() { command -v "$1" >/dev/null 2>&1 || die "缺少命令：$1"; }
while [[ $# -gt 0 ]]; do
  case "$1" in
    --target-dir) [[ $# -ge 2 ]] || die '--target-dir 缺少值'; TARGET_DIR="$2"; shift 2 ;;
    --services) [[ $# -ge 2 ]] || die '--services 缺少值'; SERVICES="$2"; shift 2 ;;
    --confirm-store-id) [[ $# -ge 2 ]] || die '--confirm-store-id 缺少值'; STORE_ID="$2"; shift 2 ;;
    --operator-id) [[ $# -ge 2 ]] || die '--operator-id 缺少值'; OPERATOR_ID="$2"; shift 2 ;;
    -h|--help) printf '%s\n' '用法：bash upgrade.sh [--target-dir 目录] --services 组件组[,组件组...] [--confirm-store-id ID --operator-id ID]' 'backend 升级前须按维护流程预览并确认 Store ID 与操作人 ID。端口沿用目标机配置。'; exit 0 ;;
    *) die "未知参数：$1" ;;
  esac
done
if [[ -z "$SERVICES" && -f "$PACKAGE_ROOT/metadata/upgrade-components.txt" ]]; then SERVICES="$(tr -d '\r\n' < "$PACKAGE_ROOT/metadata/upgrade-components.txt")"; fi
[[ -n "$SERVICES" ]] || die '必须使用 --services 指定升级组件组'
[[ -f "$PACKAGE_ROOT/verify-upgrade.sh" ]] || die '缺少 verify-upgrade.sh，拒绝开始升级'
IFS=',' read -r -a selected_groups <<< "$SERVICES"
for group in "${selected_groups[@]}"; do
  case "$group" in
    backend|frontend|mysql|openfga|redis|elasticsearch|minio|milvus|sandbox|gateway|ft|app-runtime|all) ;;
    *) die "未知组件组：$group" ;;
  esac
done
[[ "$SERVICES" == all || ",${SERVICES}," != *,all,* ]] || die '组件组 all 不能与其他组同时选择'
UPGRADE_BACKEND=false
case ",$SERVICES," in *,backend,*|*,all,*) UPGRADE_BACKEND=true ;; esac
if [[ "$UPGRADE_BACKEND" == true ]]; then
  [[ -n "$STORE_ID" && "$OPERATOR_ID" =~ ^[1-9][0-9]*$ ]] || die 'backend 升级须提供维护确认的 --confirm-store-id 和正整数 --operator-id'
elif [[ -n "$STORE_ID" || -n "$OPERATOR_ID" ]]; then
  die '知识工具升级参数仅适用于 backend 组件组'
fi
[[ -d "$TARGET_DIR/docker" && -f "$TARGET_DIR/docker/.env" && -f "$TARGET_DIR/docker/docker-compose.yml" ]] || die "目标目录没有可升级的 BiSheng Compose 部署：$TARGET_DIR"
mkdir -p "$LOG_DIR"
require_command docker
require_command sha256sum
(
  cd "$PACKAGE_ROOT"
  sha256sum -c metadata/SHA256SUMS
) || die '离线包校验失败，尚未修改目标部署'
if docker compose version >/dev/null 2>&1; then COMPOSE=(docker compose); elif command -v docker-compose >/dev/null 2>&1; then COMPOSE=(docker-compose); else die '未找到 docker compose 或 docker-compose'; fi
HOST_ARCH="$(uname -m)"
PACKAGE_ARCH="$(sed -n 's/.*"arch"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$PACKAGE_ROOT/metadata/manifest.json" | head -n 1)"
[[ -n "$PACKAGE_ARCH" ]] || die 'manifest.json 缺少 arch 字段'
case "$HOST_ARCH:$PACKAGE_ARCH" in x86_64:amd64|amd64:amd64|aarch64:arm64|arm64:arm64) ;; *) die "离线包架构 ${PACKAGE_ARCH} 与目标机 ${HOST_ARCH} 不匹配" ;; esac
gzip -dc "$PACKAGE_ROOT/images/images.tar.gz" | docker load >"$LOG_DIR/docker-load-upgrade.log" 2>&1 || die '镜像导入失败'

BACKUP="$TARGET_DIR/backup/package-upgrade-$(date +%Y%m%d%H%M%S)"
mkdir -p "$BACKUP"
cp -a "$TARGET_DIR/docker/.env" "$BACKUP/.env"
cp -a "$TARGET_DIR/docker/docker-compose.yml" "$BACKUP/docker-compose.yml"
if [[ -f "$TARGET_DIR/docker/docker-compose.windows.yml" ]]; then cp -a "$TARGET_DIR/docker/docker-compose.windows.yml" "$BACKUP/docker-compose.windows.yml"; fi

while IFS= read -r -d '' source_file; do
  relative=${source_file#"$PACKAGE_ROOT/docker/"}
  [[ "$relative" == .env || "$relative" == data/* || "$relative" == */data/* || "$relative" == .credential-security/* || "$relative" == */.credential-security/* ]] && continue
  destination="$TARGET_DIR/docker/$relative"
  mkdir -p "$(dirname "$destination")"
  cp -a "$source_file" "$destination"
done < <(find "$PACKAGE_ROOT/docker" -type f -print0)
find "$TARGET_DIR/docker" -type f -name '*.sh' -exec sed -i 's/\r$//' {} +
touch "$TARGET_DIR/.yw_harness_managed"
while IFS= read -r line; do
  [[ "$line" =~ ^([A-Za-z_][A-Za-z0-9_]*)= ]] || continue
  key=${BASH_REMATCH[1]}
  grep -qE "^[[:space:]]*(export[[:space:]]+)?${key}[[:space:]]*=" "$TARGET_DIR/docker/.env" && continue
  printf '%s\n' "$line" >> "$TARGET_DIR/docker/.env"
done < "$PACKAGE_ROOT/docker/.env"

awk -F'"' '/"ref"[[:space:]]*:/ {ref=$4} /"env"[[:space:]]*:/ {env=$4; if (ref != "") {print env "\t" ref; ref=""}}' "$PACKAGE_ROOT/metadata/manifest.json" | while IFS=$'\t' read -r key ref; do
  case "$key" in
    BISHENG_BACKEND_IMAGE) group=backend ;;
    BISHENG_SANDBOX_IMAGE) group=sandbox ;;
    BISHENG_FRONTEND_IMAGE) group=frontend ;;
    MYSQL_IMAGE) group=mysql ;;
    OPENFGA_IMAGE) group=openfga ;;
    REDIS_IMAGE) group=redis ;;
    ELASTICSEARCH_IMAGE) group=elasticsearch ;;
    MINIO_IMAGE) group=minio ;;
    MILVUS_IMAGE|ETCD_IMAGE) group=milvus ;;
    BISHENG_GATEWAY_IMAGE) group=gateway ;;
    BISHENG_FT_IMAGE) group=ft ;;
    BISHENG_RUNTIME_MANAGER_IMAGE|BISHENG_APP_PROXY_IMAGE|BISHENG_APP_PYTHON_IMAGE|BISHENG_APP_PYTHON_PREPARER_IMAGE|BISHENG_APP_NODE_IMAGE|BISHENG_APP_NODE_PREPARER_IMAGE|BISHENG_APP_STATIC_IMAGE|DOCKER_SOCKET_PROXY_IMAGE) group=app-runtime ;;
    *) group= ;;
  esac
  if [[ "$SERVICES" == all || ",$SERVICES," == *",$group,"* ]]; then printf '%s\t%s\n' "$key" "$ref"; fi
done > "$LOG_DIR/upgrade-images.tsv"
while IFS=$'\t' read -r key ref; do
  [[ -n "$key" && -n "$ref" ]] || continue
  docker image inspect "$ref" >/dev/null 2>&1 || die "本地缺少待升级镜像：$key=$ref"
  if grep -qE "^[[:space:]]*(export[[:space:]]+)?${key}[[:space:]]*=" "$TARGET_DIR/docker/.env"; then
    sed -i -E "s|^([[:space:]]*(export[[:space:]]+)?${key}[[:space:]]*=).*|\1${ref}|" "$TARGET_DIR/docker/.env"
  else
    printf '%s=%s\n' "$key" "$ref" >> "$TARGET_DIR/docker/.env"
  fi
done < "$LOG_DIR/upgrade-images.tsv"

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
  ' "$TARGET_DIR/docker/.env"
}
export BISHENG_FRONTEND_PORT="$(env_value BISHENG_FRONTEND_PORT)"
export BISHENG_MYSQL_PORT="$(env_value BISHENG_MYSQL_PORT)"
export BISHENG_REDIS_PORT="$(env_value BISHENG_REDIS_PORT)"

cd "$TARGET_DIR/docker"
"${COMPOSE[@]}" --env-file .env config --quiet || die '升级后的 Compose 配置校验失败，服务尚未重启'

profile_args=()
case ",$SERVICES," in *,gateway,*|*,all,*) profile_args+=(--profile gateway) ;; esac
case ",$SERVICES," in *,app-runtime,*|*,all,*) profile_args+=(--profile app-runtime) ;; esac
case ",$SERVICES," in *,ft,*|*,all,*) profile_args+=(--profile ft) ;; esac

service_args=()
case ",$SERVICES," in
  *,all,*) service_args=() ;;
  *)
    [[ ",$SERVICES," == *,frontend,* ]] && service_args+=(frontend)
    [[ ",$SERVICES," == *,mysql,* ]] && service_args+=(mysql mysql-init)
    [[ ",$SERVICES," == *,openfga,* ]] && service_args+=(openfga-migrate openfga)
    [[ ",$SERVICES," == *,redis,* ]] && service_args+=(redis)
    [[ ",$SERVICES," == *,elasticsearch,* ]] && service_args+=(elasticsearch)
    [[ ",$SERVICES," == *,minio,* ]] && service_args+=(minio)
    [[ ",$SERVICES," == *,milvus,* ]] && service_args+=(etcd milvus)
    [[ ",$SERVICES," == *,sandbox,* ]] && service_args+=(code-runner-1 code-runner-2)
    [[ ",$SERVICES," == *,gateway,* ]] && service_args+=(gateway gateway-db-init)
    [[ ",$SERVICES," == *,ft,* ]] && service_args+=(ft_server)
    [[ ",$SERVICES," == *,app-runtime,* ]] && service_args+=(runtime-manager app-proxy egress-proxy docker-socket-proxy)
    ;;
esac
[[ ${#service_args[@]} -gt 0 || "$SERVICES" == all || "$UPGRADE_BACKEND" == true ]] || die '没有识别到可升级的组件组'
if [[ "$UPGRADE_BACKEND" == true ]]; then
  if docker compose version >/dev/null 2>&1; then
    "${COMPOSE[@]}" --env-file .env "${profile_args[@]}" up -d --no-deps --no-build --pull never backend 2>&1 | tee "$LOG_DIR/upgrade.log"
  else
    "${COMPOSE[@]}" --env-file .env "${profile_args[@]}" up -d --no-deps --no-build backend 2>&1 | tee "$LOG_DIR/upgrade.log"
  fi
  "${COMPOSE[@]}" --env-file .env exec -T backend python scripts/register_work_knowledge_tool.py --apply --confirm-store-id "$STORE_ID" --operator-id "$OPERATOR_ID" 2>&1 | tee "$LOG_DIR/knowledge-upgrade.log"
  service_args+=(backend_worker)
fi
if docker compose version >/dev/null 2>&1; then
  "${COMPOSE[@]}" --env-file .env "${profile_args[@]}" up -d --no-build --pull never "${service_args[@]}" 2>&1 | tee "$LOG_DIR/upgrade.log"
else
  "${COMPOSE[@]}" --env-file .env "${profile_args[@]}" up -d --no-build "${service_args[@]}" 2>&1 | tee "$LOG_DIR/upgrade.log"
fi
if ! bash "$PACKAGE_ROOT/verify-upgrade.sh" --target-dir "$TARGET_DIR" --services "$SERVICES" 2>&1 | tee "$LOG_DIR/verify-upgrade.log"; then
  printf '升级验证失败，最后日志如下：\n' >&2
  tail -n 80 "$LOG_DIR/verify-upgrade.log" >&2 || true
  die '升级验证失败，请检查 logs/package/verify-upgrade.log'
fi
printf '离线升级完成：%s\n' "$TARGET_DIR"
