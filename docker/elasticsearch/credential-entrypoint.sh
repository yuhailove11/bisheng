#!/usr/bin/env bash
set -euo pipefail

vendor=/opt/bitnami/scripts/elasticsearch/entrypoint.sh
command=/opt/bitnami/scripts/elasticsearch/run.sh

if [[ $(id -u) = 0 ]]; then
  password=$(cat /run/secrets/elasticsearch.password)
  unset ELASTICSEARCH_PASSWORD_FILE
  exec setpriv --reuid 1001 --regid 0 --groups 0,197121 \
    env ELASTICSEARCH_PASSWORD="$password" "$vendor" "$command"
fi

exec "$vendor" "$command"
