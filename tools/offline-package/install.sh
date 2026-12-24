#!/usr/bin/env bash
set -euo pipefail
umask 077

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PACKAGE_ROOT="$SCRIPT_DIR"
TARGET_DIR="${YW_HARNESS_DEPLOY_DIR:-}"
if [[ -z "$TARGET_DIR" && -f "$SCRIPT_DIR/metadata/deploy-target.txt" ]]; then TARGET_DIR="$(tr -d '\r\n' < "$SCRIPT_DIR/metadata/deploy-target.txt")"; fi
TARGET_DIR="${TARGET_DIR:-/usr/local/yw_harness}"
LOG_DIR="$TARGET_DIR/logs/package"

die() { printf '离线安装失败：%s\n' "$*" >&2; exit 1; }
require_command() { command -v "$1" >/dev/null 2>&1 || die "缺少命令：$1"; }
trap 'printf "离线安装失败：第 %s 行，命令：%s\n" "$LINENO" "$BASH_COMMAND" >&2' ERR

while [[ $# -gt 0 ]]; do
  case "$1" in
    --target-dir)
      [[ $# -ge 2 && -n "$2" ]] || die '--target-dir 缺少值'
      TARGET_DIR="$2"
      shift 2
      ;;
    -h|--help)
      printf '%s\n' '用法：bash install.sh [--target-dir 目录]' '默认部署目录：/usr/local/yw_harness' \
        '首次安装自动识别宿主机 IPv4 和 Web 端口。指定登录入口示例：BISHENG_PUBLIC_ORIGIN=https://ai.example.com bash install.sh'
      exit 0
      ;;
    *) die "未知参数：$1" ;;
  esac
done
LOG_DIR="$TARGET_DIR/logs/package"

require_command docker
require_command bash
require_command sha256sum
require_command gzip

if docker compose version >/dev/null 2>&1; then
  COMPOSE=(docker compose)
elif command -v docker-compose >/dev/null 2>&1; then
  COMPOSE=(docker-compose)
else
  die '未找到 docker compose 或 docker-compose'
fi

MANIFEST="$PACKAGE_ROOT/metadata/manifest.json"
CHECKSUMS="$PACKAGE_ROOT/metadata/SHA256SUMS"
IMAGE_ARCHIVE="$PACKAGE_ROOT/images/images.tar.gz"
VERIFY_SCRIPT="$PACKAGE_ROOT/verify-install.sh"
[[ -f "$MANIFEST" ]] || die '缺少 metadata/manifest.json'
[[ -f "$CHECKSUMS" ]] || die '缺少 metadata/SHA256SUMS'
[[ -f "$VERIFY_SCRIPT" ]] || die '缺少 verify-install.sh，拒绝开始安装'
(
  cd "$PACKAGE_ROOT"
  printf '阶段 1/6：校验离线包文件（镜像包较大时需要几分钟）\n'
  sha256sum -c metadata/SHA256SUMS
) || die '离线包校验失败，尚未修改目标目录'

if [[ ! -d "$TARGET_DIR" ]]; then
  printf '首次部署，正在创建目标目录：%s\n' "$TARGET_DIR"
fi
mkdir -p "$TARGET_DIR" "$LOG_DIR" || die "无法创建目标部署目录：$TARGET_DIR"
if [[ -e "$TARGET_DIR/docker" && ! -f "$TARGET_DIR/.yw_harness_managed" ]]; then
  die "目标目录已有非本工具管理的部署：$TARGET_DIR"
fi

ARCH="$(uname -m)"
EXPECTED_ARCH="$(sed -n 's/.*"arch"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$MANIFEST" | head -n 1)"
[[ -n "$EXPECTED_ARCH" ]] || die 'manifest.json 缺少 arch 字段'
case "$ARCH:$EXPECTED_ARCH" in
  x86_64:amd64|amd64:amd64|aarch64:arm64|arm64:arm64) ;;
  *) die "离线包架构 ${EXPECTED_ARCH} 与目标机 ${ARCH} 不匹配" ;;
esac

[[ -f "$IMAGE_ARCHIVE" ]] || die '缺少 images/images.tar.gz'
mkdir -p "$TARGET_DIR/metadata" "$TARGET_DIR/images"
printf '阶段 2/6：准备目标目录并复制清单\n'
cp -f "$MANIFEST" "$TARGET_DIR/metadata/manifest.json"
cp -f "$CHECKSUMS" "$TARGET_DIR/metadata/SHA256SUMS"
cp -f "$IMAGE_ARCHIVE" "$TARGET_DIR/images/images.tar.gz"
printf '阶段 3/6：导入 Docker 镜像（正在处理 images/images.tar.gz）\n'
if ! gzip -dc "$IMAGE_ARCHIVE" | docker load >"$LOG_DIR/docker-load.log" 2>&1; then
  printf '镜像导入失败，最后日志如下：\n' >&2
  tail -n 50 "$LOG_DIR/docker-load.log" >&2 || true
  die '镜像导入失败，详见 logs/package/docker-load.log'
fi
(
  cd "$TARGET_DIR"
  sha256sum metadata/manifest.json images/images.tar.gz > metadata/SHA256SUMS
)

mkdir -p "$TARGET_DIR/docker"
printf '阶段 4/6：复制 Compose 配置和部署脚本\n'
preserved_env=''
if [[ -f "$TARGET_DIR/docker/.env" ]]; then
  preserved_env=$(mktemp "$TARGET_DIR/.env-preserve.XXXXXX") || die '无法暂存目标机 .env'
  cp -f "$TARGET_DIR/docker/.env" "$preserved_env" || die '无法暂存目标机 .env'
fi
cp -a "$PACKAGE_ROOT/docker/." "$TARGET_DIR/docker/"
if [[ -f "$TARGET_DIR/docker/secrets/bootstrap.env" ]]; then
  chmod 600 "$TARGET_DIR/docker/secrets/bootstrap.env" || die '无法保护集中密码配置文件权限'
fi
if [[ -n "$preserved_env" ]]; then
  cp -f "$preserved_env" "$TARGET_DIR/docker/.env" || die '无法恢复目标机 .env'
  rm -f "$preserved_env"
fi
package_values_file=$(sed -n 's/^[[:space:]]*BISHENG_CREDENTIAL_VALUES_FILE[[:space:]]*=[[:space:]]*//p' "$PACKAGE_ROOT/docker/.env" | head -n 1 | tr -d '\r')
target_values_file=$(sed -n 's/^[[:space:]]*BISHENG_CREDENTIAL_VALUES_FILE[[:space:]]*=[[:space:]]*//p' "$TARGET_DIR/docker/.env" | head -n 1 | tr -d '\r')
if [[ -n "$package_values_file" && -z "$target_values_file" ]]; then
  env_tmp=$(mktemp "$TARGET_DIR/docker/.env.XXXXXX") || die '无法准备集中密码配置'
  awk -v value="$package_values_file" '
    BEGIN { found=0 }
    /^[[:space:]]*BISHENG_CREDENTIAL_VALUES_FILE[[:space:]]*=/ {
      if (!found) print "BISHENG_CREDENTIAL_VALUES_FILE=" value
      found=1
      next
    }
    { print }
    END { if (!found) print "BISHENG_CREDENTIAL_VALUES_FILE=" value }
  ' "$TARGET_DIR/docker/.env" > "$env_tmp" || die '无法写入集中密码配置'
  chmod 600 "$env_tmp"
  mv -f "$env_tmp" "$TARGET_DIR/docker/.env"
fi
# Windows 打包源可能带 CRLF，Linux source 路径会把回车当成文件名的一部分。
find "$TARGET_DIR/docker" -type f -name '*.sh' -exec sed -i 's/\r$//' {} +
cr=$(printf '\r')
bad_shell_files=$(find "$TARGET_DIR/docker" -type f -name '*.sh' -exec grep -Il "$cr" {} + || true)
[[ -z "$bad_shell_files" ]] || die "Shell 脚本仍包含 CRLF 行尾：$bad_shell_files"
credential_store=$(sed -n 's/^[[:space:]]*BISHENG_CREDENTIAL_STORE[[:space:]]*=[[:space:]]*//p' "$TARGET_DIR/docker/.env" | head -n 1)
if [[ -z "$credential_store" ]]; then
  env_tmp=$(mktemp "$TARGET_DIR/docker/.env.XXXXXX") || die '无法准备凭据目录配置'
  awk -v value="$TARGET_DIR/.credential-security" '
    BEGIN { found=0 }
    /^[[:space:]]*BISHENG_CREDENTIAL_STORE[[:space:]]*=/ {
      if (!found) print "BISHENG_CREDENTIAL_STORE=" value
      found=1
      next
    }
    { print }
    END { if (!found) print "BISHENG_CREDENTIAL_STORE=" value }
  ' "$TARGET_DIR/docker/.env" > "$env_tmp" || die '无法写入凭据目录配置'
  chmod 600 "$env_tmp"
  mv -f "$env_tmp" "$TARGET_DIR/docker/.env"
fi
touch "$TARGET_DIR/.yw_harness_managed"

export YW_HARNESS_DEPLOY_DIR="$TARGET_DIR"
cd "$TARGET_DIR/docker"
chmod +x ./install.sh
printf '阶段 5/6：执行 Compose 离线安装（凭据初始化和服务启动）\n'
if ! ./install.sh --offline 2>&1 | tee "$LOG_DIR/install.log"; then
  printf 'Compose 离线安装失败，最后日志如下：\n' >&2
  tail -n 80 "$LOG_DIR/install.log" >&2 || true
  die 'Compose 离线安装失败，请检查 logs/package/install.log'
fi
printf '阶段 6/6：执行安装验证\n'
if ! bash "$VERIFY_SCRIPT" --target-dir "$TARGET_DIR" 2>&1 | tee "$LOG_DIR/verify-install.log"; then
  printf '安装验证失败，最后日志如下：\n' >&2
  tail -n 80 "$LOG_DIR/verify-install.log" >&2 || true
  die '安装验证失败，请检查 logs/package/verify-install.log'
fi
printf '离线安装完成：%s\n' "$TARGET_DIR"
