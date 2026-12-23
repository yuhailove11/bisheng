#!/usr/bin/env bash
# 验证集中密码文件会转换为安装器使用的输入清单，测试不启动容器。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/bisheng-bootstrap-test.XXXXXX")"
trap 'rm -rf -- "$TEST_ROOT"' EXIT

source "$ROOT/docker/lib/install-env.sh"
source "$ROOT/docker/lib/credential-install.sh"

die() { printf '%s\n' "$*" >&2; exit 1; }
SCRIPT_DIR="$ROOT/docker"
ENV_FILE="$TEST_ROOT/.env"
credential_store="$TEST_ROOT/store"
credential_inputs="$credential_store/inputs"
credential_config="$ROOT/docker/bisheng/config/config.yaml"
KEY_FILE="$TEST_ROOT/keys.json"
credential_deployment_id=0123456789abcdef0123456789abcdef
mkdir -p "$credential_store"

cat > "$ENV_FILE" <<EOF
BISHENG_CREDENTIAL_VALUES_FILE=$TEST_ROOT/bootstrap.env
EOF
cat > "$TEST_ROOT/bootstrap.env" <<'EOF'
MYSQL_PASSWORD='mysql-secret'
REDIS_PASSWORD='redis-secret'
MINIO_PASSWORD='minio-secret'
ELASTICSEARCH_PASSWORD='elastic-secret'
MILVUS_PASSWORD='milvus-secret'
EOF

credential_tool() {
  local out inputs component
  case "$1 ${2:-}" in
    requirements\ *) printf 'mysql\nredis\nminio\nelasticsearch\nmilvus\n' ;;
    artifact\ seal-input)
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --out) out=$2; shift 2 ;;
          *) shift ;;
        esac
      done
      cat > "$out"
      ;;
    validate-inputs\ *)
      while [[ $# -gt 0 ]]; do
        [[ $1 != --inputs ]] || inputs=$2
        shift
      done
      [[ -s ${inputs:-} ]]
      ;;
    *) die "未知测试调用：$*" ;;
  esac
}

credential_collect_inputs
[[ "$credential_manifest" = "$credential_inputs/inputs.yaml" ]]
grep -Fq 'mysql.password' "$credential_manifest"
grep -Fq 'minio.user' "$credential_manifest"
[[ "$(cat "$credential_inputs/mysql.password")" = mysql-secret ]]
[[ "$(cat "$credential_inputs/milvus.password")" = milvus-secret ]]
printf '集中密码配置测试通过。\n'
