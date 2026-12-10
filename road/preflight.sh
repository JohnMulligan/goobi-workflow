#!/bin/bash
set -euo pipefail

unset PW_GOOBITESTUSER

: "${DB_HOST:?}" "${DB_PORT:?}" "${DB_NAME:?}" "${DB_USER:?}" "${DB_PASSWORD:?}"
export MYSQL_PWD="${DB_PASSWORD}"

attempts=0
until table_count=$(mysql -h "${DB_HOST}" -P "${DB_PORT}" -u "${DB_USER}" -Nse "SELECT COUNT(*) FROM information_schema.tables WHERE TABLE_SCHEMA = '${DB_NAME}';" 2>&1); do
  attempts=$((attempts + 1))
  if [[ "${attempts}" -ge 15 ]]; then
    echo "preflight: cannot query database ${DB_NAME} on ${DB_HOST}:${DB_PORT} as ${DB_USER}: ${table_count}" >&2
    exit 1
  fi
  sleep 4
done

if ! [[ "${table_count}" =~ ^[0-9]+$ ]]; then
  echo "preflight: unexpected answer from database: ${table_count}" >&2
  exit 1
fi

if [[ "${table_count}" -eq 0 && "${ALLOW_DB_INIT:-false}" != "true" ]]; then
  echo "preflight: database ${DB_NAME} on ${DB_HOST} has no tables visible to ${DB_USER}; refusing to start because startup would import the blank schema. Set ALLOW_DB_INIT=true for a deliberate first install." >&2
  exit 1
fi

if [[ "${table_count}" -gt 0 && "${ALLOW_DB_INIT:-false}" == "true" ]]; then
  echo "preflight: ALLOW_DB_INIT=true but database ${DB_NAME} already has ${table_count} tables; set it back to false." >&2
  exit 1
fi

base_path="${WORKFLOW_BASE_PATH-/workflow}"
if [[ "${base_path}" == "/" ]]; then
  webapp_name="ROOT"
else
  webapp_name="${base_path#/}"
  webapp_name="${webapp_name//\//#}"
fi
webapps="${CATALINA_HOME}/webapps"
if [[ "${webapp_name}" != "workflow" && -d "${webapps}/${webapp_name}/WEB-INF" && ! -d "${webapps}/workflow" ]]; then
  mv "${webapps}/${webapp_name}" "${webapps}/workflow"
fi

exec /run.sh
