#!/usr/bin/env bash
# Starts the project's sandbox interactively. Usage: cs run [--instance NAME] [claude args]
set -euo pipefail

HOST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "${HOST_DIR}/lib.sh"
cs_project_env
cs_take_instance "$@"; shift "$CS_TAKEN"

cd "$CS_PROJECT_DIR"
export CS_IMAGE_TAG="${CS_IMAGE_TAG:-$CS_PROJECT_TAG}"
cs_ensure_image

# Name the container cs-<repo>[.<instance>], or with -2, -3... while another is running.
# A stopped container with the chosen name is removed, so every run is fresh
# (and CS_DOCKER_FLAGS may include --restart, which cannot be combined with --rm).
if [ -z "${CS_CONTAINER_NAME:-}" ]; then
    base=$(cs_container_name); CS_CONTAINER_NAME=$base
    n=1
    while [ "$(docker inspect -f '{{.State.Running}}' "$CS_CONTAINER_NAME" 2>/dev/null || true)" = true ]; do
        n=$((n + 1)); CS_CONTAINER_NAME="${base}-$n"
    done
    docker rm "$CS_CONTAINER_NAME" >/dev/null 2>&1 || true
    export CS_CONTAINER_NAME
fi

exec bash "${HOST_DIR}/claude-sandbox.sh" --name "${CS_PROJECT_NAME}${CS_INSTANCE:+.$CS_INSTANCE}" "$@"
