#!/usr/bin/env bash

# Copyright © 2025, SAS Institute Inc., Cary, NC, USA.  All Rights Reserved.
# SPDX-License-Identifier: Apache-2.0

set -e -o pipefail

function check_files() {
  [ -f "${1}/sas-esp-esi.yaml" ] || {
    echo >&2 "ESI configuration file (${1}/sas-esp-esi.yaml) missing."
    exit 1
  }

  if [ -z "${SIM_ESI_PROVISION_CLUSTER}" ]; then
    [ -f "${1}/kubeconfig.yaml" ] || {
      echo >&2 "Cluster kubeconfig must exist as '${1}/kubeconfig.yaml'."
      exit 1
    }
  fi

  if [ -d "${1}/deploy/base" ]; then
    read -rp "Existing manifests found. Delete and continue? (y/[n]): " rmdir
    if [[ "${rmdir}" == [yY] ]]; then
      rm -rf "${1}/deploy/base" "${1}"/deploy/aio-*.yaml
    else
      exit 1
    fi
  fi
}

function check_env() {
  [ -n "${SAS_CR_HOST}" ] || {
    echo >&2 "Required environment variable unset: SAS_CR_HOST"
    exit 1
  }

  if [ -z "${SIM_ESI_PROVISION_CLUSTER}" ]; then
    [ -n "${PG_HOSTNAME}" ] || {
      echo >&2 "Required environment variable unset: PG_HOSTNAME"
      exit 1
    }
  elif [ -n "${SIM_ESI_PROVISION_CLUSTER}" ] && [ -z "${SIM_ESI_PROVISION_POSTGRES}" ]; then
    [ -n "${PG_HOSTNAME}" ] || {
      echo >&2 "Required environment variable unset: PG_HOSTNAME"
      exit 1
    }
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

  [ -n "${SIM_ADMIN_USER}" ] || {
    echo >&2 "Required environment variable unset: SIM_ADMIN_USER"
    exit 1
  }

  [ -n "${SIM_ADMIN_PASS}" ] || {
    echo >&2 "Required environment variable unset: SIM_ADMIN_PASS"
    exit 1
  }

  [ -n "${SIM_ESM_CLIENT_ID}" ] || {
    export SIM_ESM_CLIENT_ID="sim-esm-client"
  }

  [ -n "${SIM_ESM_CLIENT_SECRET}" ] || {
    SIM_ESM_CLIENT_SECRET="$(head -c 24 /dev/urandom | base64 -w 0)"
    export SIM_ESM_CLIENT_SECRET
  }

}

function parse_config() {
  # Variables:
  espconf="${1}/sas-esp-esi.yaml"
  ESP_NS="$(yq -r '.deployment.namespace' "${espconf}")"
  export ESP_NS

  ESP_PVC="$(yq -r '.deployment.project.pvcName' "${espconf}")"
  export ESP_PVC

  ESP_FQDN="$(yq -r '.deployment.domainName' "${espconf}")"
  export ESP_FQDN

  ESP_COMPOP_IMG="$(yq -r '.deployment.container.image.espComputationalOperator' "${espconf}")"
  export ESP_COMPOP_IMG

  if [ -n "${SIM_ESI_PROVISION_CLUSTER}" ]; then
    RESOURCE_PREFIX="$(yq -r '.infrastructure.resourcePrefix' "${espconf}")"
    export RESOURCE_PREFIX
  fi
}

function replace_in_envfile() {
  if ! sed -i.bak "s/^${1}=.*/${1}='${2}'/" "${SAS_ESP_ESI_WORK_DIR}/sim-esi.env"; then
    echo >&2 "Error updating ${1} in env file. Reverting changes."
    mv "${SAS_ESP_ESI_WORK_DIR}/sim-esi.env.bak" "${SAS_ESP_ESI_WORK_DIR}/sim-esi.env"
    exit 1
  fi
  rm "${SAS_ESP_ESI_WORK_DIR}/sim-esi.env.bak"
}

function maybe_update_envfile() {
  if [ -n "${SIM_ESI_PROVISION_CLUSTER}" ]; then
    replace_in_envfile "RESOURCE_PREFIX" "${RESOURCE_PREFIX}"
    replace_in_envfile "ESP_NS" "${ESP_NS}"
    replace_in_envfile "BASE_URL" "${ESP_FQDN}"

    if [ -n "${SIM_ESI_PROVISION_POSTGRES}" ]; then
      # Override and replace PG_HOSTNAME if provisioning new instance.
      export PG_HOSTNAME="${RESOURCE_PREFIX}-postgres.postgres.database.azure.com"
      replace_in_envfile "PG_HOSTNAME" "${PG_HOSTNAME}"
    fi
  fi
}

# shellcheck disable=SC2016 # disable no-expansion warning; we want to pass names, not values, to envsubst.
# Environment variables to be included in envsubst calls:
target_env_vars=(
'$ESP_NS' '$ESP_PVC' '$ESP_FQDN' '$PG_HOSTNAME' '$ESP_RWX_STORAGECLASS'
'$ESP_COMPOP_IMG' '$SIM_CLIENT_IMG' '$SIM_SERVER_IMG'
'$SIM_ADMIN_USER' '$SIM_ADMIN_PASS'
'$SIM_VIYA_HOST'
'$SIM_ESM_CLIENT_ID' '$SIM_ESM_CLIENT_SECRET'
)

function generate_and_patch() {
  "${SAS_ESP_ESI_WORK_DIR}/scripts/sas-esp-esi.sh" workflow run --stage deploy --task k8s-generate
  cp "${1}/postgres-kustomization.yaml" "${1}/deploy/base/namespace/postgres/kustomization.yaml"
  kubectl kustomize "${1}/deploy/sim/" | envsubst "${target_env_vars[*]}" > "${1}/deploy/aio-sim.yaml"

  # Workaround for default db issue when using Azure PostgreSQL, connecting
  # to the 'template1' system database when creating ESP/SIM db.
  # Should be removed when fix is implemented in ESI Core embedded assets.
  _sed_ext='.bak'
  _sim_aio="${1}/deploy/aio-sim.yaml"
  if sed -i"${_sed_ext}" 's/\gexec" | psql/\gexec" | psql -d template1/g' "${_sim_aio}"; then
    # Replace successful, remove backup.
    rm "${_sim_aio}${_sed_ext}"
  else
    # Error encountered during replacement. Revert to backup and abort.
    echo
    echo >&2 "Error from sed command. Reverting ${_sim_aio}."
    mv "${_sim_aio}${_sed_ext}" "${_sim_aio}"
    exit 1
  fi
}

function deploy_sim() {
  kubectl --kubeconfig "${1}/kubeconfig.yaml" apply -f "${1}/deploy/aio-cluster.yaml"
  kubectl --kubeconfig "${1}/kubeconfig.yaml" apply -f "${1}/deploy/aio-sim.yaml"

  echo
  echo "Waiting for deployment availability (timeout: 20m)..."
  echo

  kubectl --kubeconfig "${1}/kubeconfig.yaml" --namespace "${ESP_NS}" \
    wait --for=condition=available --timeout 20m --all deployments
}

SAS_ESP_ESI_WORK_DIR="$(realpath "$(dirname "${BASH_SOURCE[0]}")")"
export SAS_ESP_ESI_WORK_DIR

echo "Validating environment..."

[ -f "${SAS_ESP_ESI_WORK_DIR}/sim-esi.env" ] || {
  echo >&2 "No env file found at ${SAS_ESP_ESI_WORK_DIR}/sim-esi.env. Run init.sh, edit file, and try again."
  exit 1
}

set -o allexport
source "${SAS_ESP_ESI_WORK_DIR}/sim-esi.env"
set +o allexport

check_env
check_files "${SAS_ESP_ESI_WORK_DIR}"

echo
echo "Updating sim-esi.env with provided/generated resource details..."
parse_config "${SAS_ESP_ESI_WORK_DIR}"
maybe_update_envfile

if [ -n "${SIM_ESI_PROVISION_CLUSTER}" ]; then
  echo
  echo "Provisioning infrastructure..."
  "${SAS_ESP_ESI_WORK_DIR}/provision.sh"
  if [ -n "${SIM_ESI_PROVISION_POSTGRES}" ]; then
    echo
    echo "Provisioning PostgreSQL flexible server..."
    "${SAS_ESP_ESI_WORK_DIR}/azure-postgres.sh"
  fi
fi

echo
echo "Generating and patching Kubernetes resource manifests..."
generate_and_patch "${SAS_ESP_ESI_WORK_DIR}"

echo
echo "Deploying SIM..."
echo
deploy_sim "${SAS_ESP_ESI_WORK_DIR}"

echo
echo "Deployment complete!"
echo
echo "                 SIM: https://${ESP_FQDN}"
echo "Keycloak admin panel: https://${ESP_FQDN}/keycloak/admin/sas-esp/console"
