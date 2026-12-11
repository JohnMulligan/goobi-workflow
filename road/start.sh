#!/bin/bash
set -euo pipefail

GOOBI_HOME="${GOOBI_HOME:-/opt/digiverso/goobi}"
TEMPLATE_DIR="${TEMPLATE_DIR:-/workflow-template}"
CONFIG_PY="${CONFIG_PY:-/config.py}"
LOG_MOUNT="${CATALINA_HOME}/logs"
WEBAPPS="${CATALINA_HOME}/webapps"
RUN_USER="user"
UPSTREAM_RUN_SH="${UPSTREAM_RUN_SH:-/run.sh}"
UPSTREAM_RUN_SH_SHA256="12be7b14ce23e067ea82525572b6981f4a44eaf38fa1e5d24c5fd39287517505"

hold() {
  {
    echo
    echo "================ GOOBI WORKFLOW DID NOT START ================"
    printf '%s\n' "$@"
    echo "Nothing was changed. Fix the cause, then run: docker compose restart workflow"
    echo "==============================================================="
  } >&2
  trap 'exit 1' TERM INT
  while :; do
    sleep 3600 &
    wait $!
  done
}

unset PW_GOOBITESTUSER

if [[ -f "${UPSTREAM_RUN_SH}" ]]; then
  image_sha="$(sha256sum "${UPSTREAM_RUN_SH}" | cut -d' ' -f1)"
  if [[ "${image_sha}" != "${UPSTREAM_RUN_SH_SHA256}" ]]; then
    {
      echo "startup: WARNING: the Goobi startup script in this image (${UPSTREAM_RUN_SH}) differs from the version road/start.sh was reviewed against."
      echo "startup: WARNING: image ${image_sha}, reviewed ${UPSTREAM_RUN_SH_SHA256}. Review as described in road/startup.md."
    } >&2
  fi
else
  echo "startup: WARNING: ${UPSTREAM_RUN_SH} not found in this image; review road/start.sh as described in road/startup.md." >&2
fi

missing=()
for v in DB_HOST DB_PORT DB_NAME DB_USER DB_PASSWORD WORKFLOW_UID WORKFLOW_GID WORKFLOW_BASE_PATH; do
  [[ -n "${!v:-}" ]] || missing+=("$v")
done
if [[ "${#missing[@]}" -gt 0 ]]; then
  hold "Missing settings: ${missing[*]}" "Set them in .env on the host."
fi

if ! [[ "${WORKFLOW_UID}" =~ ^[1-9][0-9]*$ && "${WORKFLOW_GID}" =~ ^[1-9][0-9]*$ ]]; then
  hold "WORKFLOW_UID and WORKFLOW_GID must be numeric and not 0 (got '${WORKFLOW_UID}' and '${WORKFLOW_GID}')."
fi

if [[ "${WORKFLOW_BASE_PATH}" == "/" ]]; then
  webapp_name="ROOT"
  base_path=""
elif [[ "${WORKFLOW_BASE_PATH}" =~ ^(/[a-zA-Z0-9_-]+)+$ ]]; then
  base_path="${WORKFLOW_BASE_PATH#/}"
  webapp_name="${base_path//\//#}"
else
  hold "WORKFLOW_BASE_PATH is invalid: '${WORKFLOW_BASE_PATH}'"
fi

groupmod -o -g "${WORKFLOW_GID}" "${RUN_USER}"
usermod -o -u "${WORKFLOW_UID}" "${RUN_USER}"
umask "${UMASK:-0027}"

as_user() {
  gosu "${RUN_USER}" "$@"
}

problems=()

check_dir() {
  local dir="$1" label="$2" depth="$3" found
  if [[ ! -d "${dir}" ]]; then
    problems+=("${label}: ${dir} does not exist")
    return
  fi
  if ! as_user test -r "${dir}" -a -w "${dir}" -a -x "${dir}"; then
    problems+=("${label}: uid ${WORKFLOW_UID} gid ${WORKFLOW_GID} cannot read, write and enter ${dir} ($(stat -c 'owner %u:%g mode %a' "${dir}"))")
    return
  fi
  if ! as_user bash -c 'f=$(mktemp -p "$1" .goobi_write_check.XXXXXX) && rm -f "$f"' _ "${dir}" 2>/dev/null; then
    problems+=("${label}: uid ${WORKFLOW_UID} cannot create files in ${dir}")
    return
  fi
  found=$(as_user find "${dir}" -mindepth 1 -maxdepth "${depth}" \( ! -readable -o ! -writable \) ! -type l -print 2>/dev/null | head -n 5 || true)
  if [[ -n "${found}" ]]; then
    problems+=("${label}: entries under ${dir} that uid ${WORKFLOW_UID} cannot read and write, for example:" "${found}")
  fi
}

check_dir "${GOOBI_HOME}" "instance directory" 1
check_dir "${GOOBI_HOME}/metadata" "metadata directory" 1
check_dir "${LOG_MOUNT}" "log directory" 1

if [[ "${#problems[@]}" -eq 0 ]]; then
  for sub in activemq config lib rulesets scripts static_assets tmp xslt plugins; do
    if [[ ! -d "${GOOBI_HOME}/${sub}" ]] && ! as_user mkdir -p "${GOOBI_HOME}/${sub}" 2>/dev/null; then
      problems+=("instance directory: cannot create ${GOOBI_HOME}/${sub}")
      continue
    fi
    check_dir "${GOOBI_HOME}/${sub}" "${sub} directory" 6
  done
fi

if [[ "${#problems[@]}" -gt 0 ]]; then
  hold "File permission check failed for the Goobi service account (uid ${WORKFLOW_UID}, gid ${WORKFLOW_GID}):" \
    "${problems[@]}" \
    "" \
    "Startup never changes ownership or modes. Follow road/permissions_install.md;" \
    "road/set_permissions.sh reports what is wrong and, with --apply, corrects it."
fi

export MYSQL_PWD="${DB_PASSWORD}"
db_query() {
  mysql -h "${DB_HOST}" -P "${DB_PORT}" -u "${DB_USER}" -Nse "$1" 2>/tmp/goobi_db_error
}

attempts=0
until table_count=$(db_query "SELECT COUNT(*) FROM information_schema.tables WHERE TABLE_SCHEMA = '${DB_NAME}';"); do
  attempts=$((attempts + 1))
  if [[ "${attempts}" -ge 15 ]]; then
    hold "Cannot query database ${DB_NAME} on ${DB_HOST}:${DB_PORT} as ${DB_USER}:" "$(cat /tmp/goobi_db_error)"
  fi
  sleep 4
done

if ! [[ "${table_count}" =~ ^[0-9]+$ ]]; then
  hold "Unexpected answer from the database:" "${table_count}"
fi

allow_init="${ALLOW_DB_INIT:-false}"
if [[ "${table_count}" -eq 0 && "${allow_init}" != "true" ]]; then
  hold "Database ${DB_NAME} on ${DB_HOST} has no tables visible to ${DB_USER}." \
    "Starting would import the blank Goobi schema, so startup stopped here." \
    "For a deliberate first install set ALLOW_DB_INIT=true in .env, start once, then set it back to false."
fi
if [[ "${table_count}" -gt 0 && "${allow_init}" == "true" ]]; then
  hold "ALLOW_DB_INIT=true but database ${DB_NAME} already has ${table_count} tables." "Set ALLOW_DB_INIT=false in .env."
fi
if [[ "${table_count}" -eq 0 ]]; then
  echo "startup: importing blank schema into empty database ${DB_NAME} (ALLOW_DB_INIT=true)"
  mysql -h "${DB_HOST}" -P "${DB_PORT}" -u "${DB_USER}" "${DB_NAME}" < "${TEMPLATE_DIR}/db/goobi_blank.sql"
fi

if [[ -d "${WEBAPPS}/workflow" ]]; then
  python3 "${CONFIG_PY}"
  if [[ "${webapp_name}" != "workflow" && ! -d "${WEBAPPS}/${webapp_name}" ]]; then
    mv "${WEBAPPS}/workflow" "${WEBAPPS}/${webapp_name}"
  fi
fi
if [[ "${webapp_name}" != "ROOT" ]]; then
  rm -rf "${WEBAPPS}/ROOT"
  mkdir "${WEBAPPS}/ROOT"
  echo "<% response.sendRedirect(\"/${base_path}/\"); %>" > "${WEBAPPS}/ROOT/index.jsp"
fi

context_file="${CATALINA_HOME}/conf/Catalina/localhost/${webapp_name}.xml"
mkdir -p "$(dirname "${context_file}")"
envsubst "\$DB_HOST \$DB_PORT \$DB_NAME \$DB_USER \$DB_PASSWORD" < "${CATALINA_HOME}/conf/workflow.xml.template" > "${context_file}"
chmod 640 "${context_file}"

find "${CATALINA_HOME}" -xdev \! -user "${RUN_USER}" -exec chown "${RUN_USER}:${RUN_USER}" '{}' +

for sub in config rulesets scripts xslt; do
  if [[ -d "${TEMPLATE_DIR}/${sub}" ]]; then
    as_user cp -r --update=none "${TEMPLATE_DIR}/${sub}/." "${GOOBI_HOME}/${sub}/"
  fi
done

if [[ -d "${TEMPLATE_DIR}/default-plugins" ]]; then
  as_user cp -r "${TEMPLATE_DIR}/default-plugins/plugins/." "${GOOBI_HOME}/plugins/"
  as_user cp -r --update=none "${TEMPLATE_DIR}/default-plugins/config/." "${GOOBI_HOME}/config/"
  as_user cp -r "${TEMPLATE_DIR}/default-plugins/lib/." "${GOOBI_HOME}/lib/"
fi

echo "startup: checks passed, starting Tomcat as uid ${WORKFLOW_UID} gid ${WORKFLOW_GID}"
exec gosu "${RUN_USER}" catalina.sh run
