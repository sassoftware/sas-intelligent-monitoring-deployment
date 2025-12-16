#!/usr/bin/env bash

# Copyright © 2025, SAS Institute Inc., Cary, NC, USA.  All Rights Reserved.
# SPDX-License-Identifier: Apache-2.0

set -e -o pipefail

function check_env() {
  # BYOC checks.
  if [ -z "${SIM_ESI_PROVISION_CLUSTER}" ]; then
    [ -n "${ESP_RWX_STORAGECLASS}" ] || {
      echo >&2 "Required environment variable unset: ESP_RWX_STORAGECLASS"
      exit 1
    }

    [ -n "${BASE_URL}" ] || {
      echo >&2 "Required environment variable unset: BASE_URL"
      exit 1
    }

    [ -n "${PG_HOSTNAME}" ] || {
          echo >&2 "Required environment variable unset: PG_HOSTNAME"
          exit 1
    }
  else
    # Provisioning checks.
    [ -n "${SIM_ESI_AZURE_SUBSCRIPTION}" ] || {
      echo >&2 "Required environment variable unset: SIM_ESI_AZURE_SUBSCRIPTION"
      exit 1
    }

    [ -n "${SIM_ESI_AZURE_REGION}" ] || {
      echo >&2 "Required environment variable unset: SIM_ESI_AZURE_REGION"
      exit 1
    }

    if [ -z "${SIM_ESI_PROVISION_POSTGRES}" ]; then
        [ -n "${PG_HOSTNAME}" ] || {
          echo >&2 "Required environment variable unset: PG_HOSTNAME"
          exit 1
        }
    else
        [ -n "${SIM_ESI_POSTGRES_SKU}" ] || {
          echo >&2 "Required environment variable unset: SIM_ESI_POSTGRES_SKU"
          exit 1
        }
        [ -n "${SIM_ESI_POSTGRES_TIER}" ] || {
          echo >&2 "Required environment variable unset: SIM_ESI_POSTGRES_TIER"
          exit 1
        }
    fi
  fi

  [ -n "${SAS_ORDERS_API_CLIENT_ID}" ] || {
    echo >&2 "Required environment variable unset: SAS_ORDERS_API_CLIENT_ID"
    exit 1
  }

  [ -n "${SAS_ORDERS_API_CLIENT_SECRET}" ] || {
    echo >&2 "Required environment variable unset: SAS_ORDERS_API_CLIENT_SECRET"
    exit 1
  }

  [ -n "${SAS_ORDER_NUMBER}" ] || {
    echo >&2 "Required environment variable unset: SAS_ORDER_NUMBER"
    exit 1
  }

  [ -n "${SAS_CADENCE_NAME}" ] || {
    echo >&2 "Required environment variable unset: SAS_CADENCE_NAME"
    exit 1
  }

  [ -n "${SAS_CADENCE_VERSION}" ] || {
    echo >&2 "Required environment variable unset: SAS_CADENCE_VERSION"
    exit 1
  }

  [ -n "${SIM_CLIENT_IMG}" ] || {
    echo >&2 "Required environment variable unset: SIM_CLIENT_IMG"
    exit 1
  }

  [ -n "${SIM_SERVER_IMG}" ] || {
    echo >&2 "Required environment variable unset: SIM_SERVER_IMG"
    exit 1
  }

  [ -n "${SAS_CR_HOST}" ] || {
    echo >&2 "Required environment variable unset: SAS_CR_HOST"
    exit 1
  }

  [ -n "${ESP_NS}" ] || {
    echo >&2 "Required environment variable unset: ESP_NS"
    exit 1
  }

  [ -n "${PG_ADMIN_USER}" ] || {
    echo >&2 "Required environment variable unset: PG_ADMIN_USER"
    exit 1
  }

  [ -n "${PG_ADMIN_PASS}" ] || {
    echo >&2 "Required environment variable unset: PG_ADMIN_PASS"
    exit 1
  }
}

function check_files() {
  [ -f "${1}/sim-esi.env" ] || {
    echo >&2 "No env file found at ${1}/sim-esi.env. Run init.sh, edit file, and try again."
    exit 1
  }

  if [ -z "${SIM_ESI_PROVISION_CLUSTER}" ]; then
    [ -f "${1}/kubeconfig.yaml" ] || {
      echo >&2 "Cluster kubeconfig must exist as '${1}/kubeconfig.yaml'."
      exit 1
    }
  fi
}

function init_credentials() {
  if [ -n "${SAS_CR_USERNAME}" ] || [ -n "${SAS_CR_PASSWORD}" ]; then
    if [ -z "${SAS_CR_USERNAME}" ] || [ -z "${SAS_CR_PASSWORD}" ]; then
      echo >&2 "Incomplete container registry credentials supplied."
      echo >&2 "The following environment variables must both be set or unset:"
      echo >&2 "  - SAS_CR_USERNAME"
      echo >&2 "  - SAS_CR_PASSWORD"
      exit 1
    fi

    cat >"${1}/sas-esp-esi.yaml" <<EOF
credentials:
  containerRegistries:
    ${SAS_CR_HOST}:
      password: ${SAS_CR_PASSWORD}
      username: ${SAS_CR_USERNAME}
EOF
  else
    echo "" > "${1}/sas-esp-esi.yaml"
  fi
}

function init_config() {
  init_credentials "${1}"

  if [ -z "${SIM_ESI_PROVISION_CLUSTER}" ]; then
    envsubst < "${1}/sas-esp-esi.yaml.tmpl" >> "${1}/sas-esp-esi.yaml"
  else
    envsubst < "${1}/esi-azure.yaml.tmpl" >> "${1}/sas-esp-esi.yaml"
  fi

  # Restrict access to the config file.
  chmod 0600 "${1}/sas-esp-esi.yaml"

  "${SAS_ESP_ESI_WORK_DIR}/scripts/sas-esp-esi.sh" configuration initialize
  "${SAS_ESP_ESI_WORK_DIR}/scripts/sas-esp-esi.sh" workflow run --stage initialize --task create-bin
}

function ensure_esi() {
  if [ -n "${SAS_CR_USERNAME}" ] && [ -n "${SAS_CR_PASSWORD}" ]; then
    echo "Logging into SAS Container Registry..."
    docker login "${SAS_CR_HOST}" -u "${SAS_CR_USERNAME}" --password-stdin  <<< "${SAS_CR_PASSWORD}"
  fi
  if ! docker pull "${SAS_ESP_ESI_CONTAINER_IMAGE_NAME}" --quiet; then
    echo >&2 "Failed to pull ESI image: ${SAS_ESP_ESI_CONTAINER_IMAGE_NAME}"
    exit 1
  fi
}

SAS_ESP_ESI_WORK_DIR="$(realpath "$(dirname "${BASH_SOURCE[0]}")")"
export SAS_ESP_ESI_WORK_DIR

set -o allexport
source "${SAS_ESP_ESI_WORK_DIR}/sim-esi.env"
set +o allexport

echo "Validating environment..."
check_files "${SAS_ESP_ESI_WORK_DIR}"
check_env

echo
echo "Ensuring ESI image is available locally..."
ensure_esi

echo
echo "Initializing ESI configuration and work directory..."
init_config "${SAS_ESP_ESI_WORK_DIR}"

echo
echo "Configuration initialized: ${SAS_ESP_ESI_WORK_DIR}/sas-esp-esi.yaml"
