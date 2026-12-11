#!/bin/bash
set -euo pipefail

repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
pinned="$(grep -E '^UPSTREAM_RUN_SH_SHA256=' "${repo_dir}/road/start.sh" | cut -d'"' -f2)"
current="$(sha256sum "${repo_dir}/install/docker/run.sh" | cut -d' ' -f1)"

if [[ "${pinned}" == "${current}" ]]; then
  echo "install/docker/run.sh matches the reviewed version (${pinned})."
  exit 0
fi

echo "install/docker/run.sh has changed since road/start.sh was reviewed against it."
echo "  reviewed: ${pinned}"
echo "  current:  ${current}"
echo "Review as described in road/startup.md."
exit 1
