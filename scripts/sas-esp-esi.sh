#!/usr/bin/env sh

# Copyright © 2025, SAS Institute Inc., Cary, NC, USA.  All Rights Reserved.
# SPDX-License-Identifier: Apache-2.0

# SAS Event Stream Processing Standalone Installer helper script.

# ##################
# Initialize variables

SAS_ESP_ESI_CONFIG="${SAS_ESP_ESI_CONFIG:-}"
SAS_ESP_ESI_WORK_DIR="${SAS_ESP_ESI_WORK_DIR:-}"
if [ -z "${SAS_ESP_ESI_WORK_DIR}" ]; then
    if [ -n "${SAS_ESP_ESI_CONFIG}" ]; then
        SAS_ESP_ESI_WORK_DIR="$(dirname "${SAS_ESP_ESI_CONFIG}")"
    fi
    if [ -z "${SAS_ESP_ESI_CONFIG}" ]; then
        SAS_ESP_ESI_WORK_DIR="$(pwd)"
    fi
fi
if [ -z "${SAS_ESP_ESI_CONFIG}" ]; then
    SAS_ESP_ESI_CONFIG="${SAS_ESP_ESI_WORK_DIR}/sas-esp-esi.yaml"
fi

# Optional ESI tool directory to hold required third-party tools
# fetched at runtime if missing. Defaults to per-work-directory subdir
# to aid in self-containment.
# If preferred, SAS_ESP_ESI_TOOL_DIR may be set to a shared tool directory
# to avoid downloading tools for each work directory.
SAS_ESP_ESI_TOOL_DIR="${SAS_ESP_ESI_TOOL_DIR:-${SAS_ESP_ESI_WORK_DIR}/bin}"

SAS_ESP_ESI_LOG_DISABLE="${SAS_ESP_ESI_LOG_DISABLE:-}"
case "${SAS_ESP_ESI_LOG_DISABLE}" in
    'true') SAS_ESP_ESI_LOG_DISABLE='true' ;;
    '1') SAS_ESP_ESI_LOG_DISABLE='true' ;;
    *) SAS_ESP_ESI_LOG_DISABLE='false' ;;
esac
if ! "${SAS_ESP_ESI_LOG_DISABLE}"; then
    SAS_ESP_ESI_LOG="${SAS_ESP_ESI_LOG:-${SAS_ESP_ESI_WORK_DIR}/output-$(date -u +%Y%m%d-%H%M%S).log}"
fi

####################
# Validations

if [ -z "${SAS_ESP_ESI_CONTAINER_IMAGE_NAME}" ]; then
  echo >&2 "Missing required environment variable: SAS_ESP_ESI_CONTAINER_IMAGE_NAME"
  exit 1
fi

if [ ! -d "${SAS_ESP_ESI_WORK_DIR}" ]; then
    echo >&2 "Missing '${SAS_ESP_ESI_WORK_DIR}' work directory."
    exit 1
fi

if [ ! -d "${SAS_ESP_ESI_TOOL_DIR}" ]; then
    if ! mkdir -p "${SAS_ESP_ESI_TOOL_DIR}"; then
        echo >&2 "Failed to create '${SAS_ESP_ESI_TOOL_DIR}' tool directory."
        exit 1
    fi
fi

if ! command -v docker >/dev/null; then
    echo >&2 "Missing 'docker' container runtime command."
    exit 1
fi

docker image ls --format='{{.Repository}}:{{.Tag}}' | grep -q "${SAS_ESP_ESI_CONTAINER_IMAGE_NAME}" || {
    docker pull "${SAS_ESP_ESI_CONTAINER_IMAGE_NAME}"
}
docker image ls --format='{{.Repository}}:{{.Tag}}' | grep -q "${SAS_ESP_ESI_CONTAINER_IMAGE_NAME}" || {
    echo >&2 "No '${SAS_ESP_ESI_CONTAINER_IMAGE_NAME}' container image found."
    exit 1
}

####################
# Log file

if ! "${SAS_ESP_ESI_LOG_DISABLE}"; then
    _log="${SAS_ESP_ESI_LOG}"
    _log_dir="$(dirname "${_log}")"
    if [ ! -d "${_log_dir}" ]; then
        if ! mkdir -p "${_log_dir}"; then
            echo >&2 "Failed to create '${_log_dir}' log directory."
            exit 1
        fi
    fi
    rm -f "${_log}"
    (umask 077; touch "${_log}")
fi

####################
# Determine if using rootless

docker info -f '{{range .SecurityOptions}}{{.}}{{"\n"}}{{end}}' | grep -qs '^name=rootless$' && _rootless='true'
echo "${_rootless}" | tr '[:upper:]' '[:lower:]' | grep -qs '^true$' && _rootless='true' || _rootless='false'

####################
# Main

if "${SAS_ESP_ESI_LOG_DISABLE}"; then
    # Disable shellcheck 'quote to prevent word splitting' check; we want word splitting here.
    # shellcheck disable=SC2046
    docker \
        'run' \
        $( if ${_rootless}; then echo ''; else echo '--env' 'HOME=/workspace'; fi ) \
        '--interactive' \
        '--rm' \
        '--tty' \
        '--volume' "${SAS_ESP_ESI_WORK_DIR}:/workspace" \
        '--user' "$( if ${_rootless}; then printf '0:0'; else printf '%s:%s' "$(id -u)" "$(id -g)"; fi )" \
        "${SAS_ESP_ESI_CONTAINER_IMAGE_NAME}" \
        "${@}"
else
    # Use named pipe with random four-digit suffix to avoid masking ESI exit status.
    _pipe_suffix="$(( $(od -An -N4 -tu /dev/urandom) % 10000 ))"
    _esi_pipe="$(printf 'esi-pipe-%04i' "${_pipe_suffix}")"
    mkfifo "${_esi_pipe}"
    tee -a "${_log}" < "${_esi_pipe}" &

    (
        echo >&2 ''
        echo >&2 "Host work directory: ${SAS_ESP_ESI_WORK_DIR}"
        echo >&2 'Container work directory: /workspace'
        echo >&2 ''
        # Disable shellcheck 'quote to prevent word splitting' check; we want word splitting here.
        # shellcheck disable=SC2046
        docker \
            'run' \
            $( if ${_rootless}; then echo ''; else echo '--env' 'HOME=/workspace'; fi ) \
            '--interactive' \
            '--rm' \
            '--tty' \
            '--volume' "${SAS_ESP_ESI_WORK_DIR}:/workspace" \
            '--volume' "${SAS_ESP_ESI_TOOL_DIR}:/workspace/bin" \
            '--user' "$( if ${_rootless}; then printf '0:0'; else printf '%s:%s' "$(id -u)" "$(id -g)"; fi )" \
            "${SAS_ESP_ESI_CONTAINER_IMAGE_NAME}" \
            "${@}"
    ) > "${_esi_pipe}" 2>&1

    # Capture exit code, remove pipe.
    _esi_exitcode=$?
    rm "${_esi_pipe}"
    exit ${_esi_exitcode}
fi
