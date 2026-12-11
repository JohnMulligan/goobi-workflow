#!/bin/bash
set -euo pipefail

usage() {
  cat <<USAGE
Usage: sudo road/set_permissions.sh [--apply] [instance] [logs] [metadata]

Reads WORKFLOW_UID, WORKFLOW_GID, GOOBI_INSTANCE_DIR, GOOBI_LOG_DIR and
GOOBI_METADATA_DIR from the .env file next to docker-compose-road.yml
(override with ENV_FILE=/path/to/.env).

Without --apply it only reports how many entries have the wrong owner,
group or mode and shows examples. With --apply it asks for confirmation,
then sets owner and group to the Goobi service account, directories to
2775, and files to owner and group read/write without world write.

Name one or more of instance, logs, metadata to limit the run; the default
is all three. Goobi workflow never runs this script.
USAGE
}

apply=false
targets=()
for arg in "$@"; do
  case "${arg}" in
    --apply) apply=true ;;
    instance|logs|metadata) targets+=("${arg}") ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done
[[ "${#targets[@]}" -gt 0 ]] || targets=(instance logs metadata)

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
env_file="${ENV_FILE:-${script_dir}/../.env}"
[[ -f "${env_file}" ]] || { echo "No .env file at ${env_file}" >&2; exit 1; }

env_value() {
  grep -E "^$1=" "${env_file}" | tail -n 1 | cut -d= -f2-
}

uid="$(env_value WORKFLOW_UID)"
gid="$(env_value WORKFLOW_GID)"
if ! [[ "${uid}" =~ ^[1-9][0-9]*$ && "${gid}" =~ ^[1-9][0-9]*$ ]]; then
  echo "WORKFLOW_UID and WORKFLOW_GID in ${env_file} must be numeric and not 0" >&2
  exit 1
fi

dirs=()
for target in "${targets[@]}"; do
  case "${target}" in
    instance) key=GOOBI_INSTANCE_DIR ;;
    logs) key=GOOBI_LOG_DIR ;;
    metadata) key=GOOBI_METADATA_DIR ;;
  esac
  dir="$(env_value "${key}")"
  if [[ -z "${dir}" || "${dir}" != /* || "${dir}" == "/" ]]; then
    echo "${key} in ${env_file} must be an absolute path other than /" >&2
    exit 1
  fi
  [[ -d "${dir}" ]] || { echo "${key}: ${dir} does not exist" >&2; exit 1; }
  dirs+=("${dir}")
done

wrong_owner=( \( ! -uid "${uid}" -o ! -gid "${gid}" \) )
wrong_dir_mode=( -type d ! -perm 2775 )
wrong_file_mode=( -type f \( ! -perm -u=rw,g=rw -o -perm -o=w \) )

report() {
  local dir="$1" label="$2"
  shift 2
  local count
  count=$(find "${dir}" "$@" -print | wc -l)
  echo "  ${label}: ${count}"
  if [[ "${count}" -gt 0 ]]; then
    find "${dir}" "$@" -printf '    %u:%g %m %p\n' | head -n 5 || true
  fi
}

echo "Service account uid:gid ${uid}:${gid} (from ${env_file})"
for dir in "${dirs[@]}"; do
  echo "${dir}"
  report "${dir}" "wrong owner or group" "${wrong_owner[@]}"
  report "${dir}" "directories not 2775" "${wrong_dir_mode[@]}"
  report "${dir}" "files not owner/group read-write, or world-writable" "${wrong_file_mode[@]}"
done

if [[ "${apply}" != "true" ]]; then
  echo "Report only. Nothing was changed. Run again with --apply to correct the entries counted above."
  exit 0
fi

if [[ "$(id -u)" -ne 0 ]]; then
  echo "--apply must be run as root (sudo)." >&2
  exit 1
fi

echo "About to change owner, group and modes under:"
printf '  %s\n' "${dirs[@]}"
read -r -p "Type yes to continue: " answer
[[ "${answer}" == "yes" ]] || { echo "Aborted. Nothing was changed."; exit 1; }

for dir in "${dirs[@]}"; do
  find "${dir}" "${wrong_owner[@]}" -exec chown -h "${uid}:${gid}" {} +
  find "${dir}" "${wrong_dir_mode[@]}" -exec chmod 2775 {} +
  find "${dir}" "${wrong_file_mode[@]}" -exec chmod ug+rw,o-w {} +
done
echo "Done. Run again without --apply to confirm every count is 0."
