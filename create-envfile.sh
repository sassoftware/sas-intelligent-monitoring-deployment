#!/usr/bin/env bash

# Copyright © 2025, SAS Institute Inc., Cary, NC, USA.  All Rights Reserved.
# SPDX-License-Identifier: Apache-2.0

set -e -o pipefail

function check_command() {
  command -v "${1}" >/dev/null 2>&1 || {
    echo >&2 "Required command not found: ${1}"
    exit 1
  }
}

function verify_environment() {
  check_command docker
  check_command mirrormgr

  if [ -z "${SAS_ORDER_CERTS_ZIP}" ]; then
    echo >&2 "Environment variable SAS_ORDER_CERTS_ZIP must be set to the path of the SAS order certificates zip."
    exit 1
  fi

  if ! [ -f "${SAS_ORDER_CERTS_ZIP}" ]; then
    echo >&2 "SAS order certificates zip not found: ${SAS_ORDER_CERTS_ZIP}"
    exit 1
  fi
}

function resolve_order_details() {
  workdir="${1}"
  image_file="${workdir}/.order_images.txt"

  echo "Retrieving image details using SAS order certificates..."
  if ! mirrormgr list remote docker tags --latest --deployment-data "${SAS_ORDER_CERTS_ZIP}" > "${image_file}"; then
    echo >&2 "Failed to retrieve image details using SAS order certificates."
    exit 1
  fi

  SAS_ESP_ESI_CONTAINER_IMAGE_NAME="$(grep -F '/sas-event-stream-processing-standalone-installer:' "${image_file}" | sort | tail -n 1)"
  [ -n "${SAS_ESP_ESI_CONTAINER_IMAGE_NAME}" ] || {
    echo >&2 "Failed to retrieve ESI image using SAS order certificates."
    exit 1
  }
  export SAS_ESP_ESI_CONTAINER_IMAGE_NAME

  SIM_CLIENT_IMG="$(grep -F '/sas-intelligent-monitoring-app:' "${image_file}"| sort | tail -n 1)"
  [ -n "${SIM_CLIENT_IMG}" ] || {
    echo >&2 "Failed to retrieve SIM client image using SAS order certificates."
    exit 1
  }
  export SIM_CLIENT_IMG

  SIM_SERVER_IMG="$(grep -F '/sas-intelligent-monitoring:' "${image_file}" | sort | tail -n 1)"
  [ -n "${SIM_SERVER_IMG}" ] || {
    echo >&2 "Failed to retrieve SIM server image using SAS order certificates."
    exit 1
  }
  export SIM_SERVER_IMG

  echo "Retrieving container registry credentials using SAS order certificates..."
  SAS_CR_USERNAME="$(mirrormgr list remote docker login user --deployment-data "${SAS_ORDER_CERTS_ZIP}")"
  [ -n "${SAS_CR_USERNAME}" ] || {
    echo >&2 "Failed to retrieve container registry username using SAS order certificates."
    exit 1
  }
  export SAS_CR_USERNAME

  SAS_CR_PASSWORD="$(mirrormgr list remote docker login password --deployment-data "${SAS_ORDER_CERTS_ZIP}")"
  [ -n "${SAS_CR_PASSWORD}" ] || {
    echo >&2 "Failed to retrieve container registry password using SAS order certificates."
    exit 1
  }
  export SAS_CR_PASSWORD

  # Clean up
  if ! rm -f "${image_file}"; then
    echo >&2 "Warning: Failed to remove temporary file ${image_file}"
  fi
}


_workdir="$(realpath "$(dirname "${BASH_SOURCE[0]}")")"

if [ -f "${_workdir}/sim-esi.env" ]; then
  read -rp "Env file exists at ${_workdir}/sim-esi.env. Overwrite? (y/[n]): " doOverwrite
  if [[ "${doOverwrite}" != [yY] ]]; then
    exit 0
  fi
fi

verify_environment
resolve_order_details "${_workdir}"

(
umask 077
cat >"${_workdir}/sim-esi.env" <<EOF
## -------- REQUIRED VARIABLES START -------- ##

# SAS Viya Orders API credentials and order details.
SAS_ORDERS_API_CLIENT_ID=''
SAS_ORDERS_API_CLIENT_SECRET=''

SAS_ORDER_NUMBER=''
# Desired cadence name. Can be 'stable' or 'lts'.
SAS_CADENCE_NAME='stable'
# Desired cadence version. Can be 'latest' or a specific
# version in 'YYYY.MM' format.
SAS_CADENCE_VERSION='latest'

# Container registry to be used for SAS images. It is recommended
# to use the official SAS container registry where possible.
# If using a mirror registry, ensure that it is up-to-date with
# SAS images for your order and that the registry is reachable
# from the cluster.
SAS_CR_HOST='cr.sas.com'
# Container registry credentials to be used for SAS images.
# Note that BOTH must be either:
#   - Non-empty strings for, e.g., public-facing registries that require auth.
#   - Empty strings for, e.g., auth-free registries on a private network.
SAS_CR_USERNAME="${SAS_CR_USERNAME:-}"
SAS_CR_PASSWORD="${SAS_CR_PASSWORD:-}"

# Full URI for ESI, SIM client, and SIM server images, e.g. cr.foo/repo/image:tag.
SAS_ESP_ESI_CONTAINER_IMAGE_NAME="${SAS_ESP_ESI_CONTAINER_IMAGE_NAME:-}"
SIM_CLIENT_IMG="${SIM_CLIENT_IMG:-}"
SIM_SERVER_IMG="${SIM_SERVER_IMG:-}"

# Target namespace for ESP and SIM deployments.
ESP_NS=''
# Viya deployment namespace. Only required for SIM-Viya integration.
VIYA_NS=''

# Fully-qualified domain name for cluster ingress.
# Ignored if cluster is provisioned by ESI, see SIM_ESI_PROVISION_CLUSTER.
BASE_URL=''

# External PostgreSQL configuration.
# Note: PG_HOSTNAME will be ignored if SIM_ESI_PROVISION_POSTGRES is used,
#       with the provided username and password being used to configure the
#       admin credentials for a freshly-created PostgreSQL (flexible) server.
PG_HOSTNAME=''
PG_ADMIN_USER=''
PG_ADMIN_PASS=''

# SIM admin credentials to be created.
SIM_ADMIN_USER=''
SIM_ADMIN_PASS=''

# ESP Project StorageClass.
# Note that the StorageClass must already exist, and that the default
# value 'sas' assumes the cluster was created using Viya IaC tooling.
# For Azure AKS this can be changed to, e.g., 'azurefile' if preferred.
ESP_RWX_STORAGECLASS='azurefile'

## -------- REQUIRED VARIABLES END -------- ##

## -------- OPTIONAL VARIABLES START -------- ##

# Prefix to use on all resources created.
# Note that there should be no resource groups, AKS cluster, etc.
# with this name.
# Note: required if SIM_ESI_PROVISION_POSTGRES is set.
RESOURCE_PREFIX=''

# Set to non-empty value to provision cluster.
SIM_ESI_PROVISION_CLUSTER=''
# Set to non-empty value to provision PostgreSQL flexible server.
# Note: Ignored if SIM_ESI_PROVISION_CLUSTER is empty/unset.
SIM_ESI_PROVISION_POSTGRES=''

# If provisioning a managed PostgreSQL server, use the following
# to configure the SKU and compute tier. See:
# https://learn.microsoft.com/en-us/azure/postgresql/flexible-server/concepts-compute
# Only effective if SIM_ESI_PROVISION_POSTGRES is a non-empty string.
SIM_ESI_POSTGRES_SKU='Standard_D2s_v3'
SIM_ESI_POSTGRES_TIER='GeneralPurpose'

# Azure subscription name. Required if SIM_ESI_PROVISION_CLUSTER is a
# non-empty string.
SIM_ESI_AZURE_SUBSCRIPTION=''
# Azure region. Required if SIM_ESI_PROVISION_CLUSTER is a non-empty string.
SIM_ESI_AZURE_REGION='eastus2'

# The kubeconfig file for the cluster on which Viya is deployed.
# Defaults to using the same cluster as SIM if unset.
VIYA_KUBECONFIG=''
# The desired client ID to be registered with SAS Logon under Viya.
# Defaults to 'simclient' if unset.
VIYA_CLIENT_ID=''
# The desired client secret to be associated with VIYA_CLIENT_ID under Viya.
# Defaults to a random 32 character secret if unset.
VIYA_CLIENT_SECRET=''
# Temporary VIYA connection info
SIM_VIYA_HOST=''

# The desired Keycloak client ID to be registered with SAS Logon under Viya.
# Ignored if related secret exists, in which case values from said secret are used.
# Defaults to 'keycloak-client' if unset and no existing secret is found.
KEYCLOAK_CLIENT_ID=''
# The desired client secret to be used for above Keycloak client under Viya.
# Ignored if related secret exists, in which case values from said secret are used.
# Defaults to a random 32 character secret if unset and no existing secret is found.
KEYCLOAK_CLIENT_SECRET=''

# The desired Keycloak client ID used for the SIM server to perform actions
# in ESM stand-alone.
# Defaults to 'sim-esm-client' if unset.
SIM_ESM_CLIENT_ID=''
# The desired client secret to be used for the SIM server's calls to ESM stand-alone.
# Defaults to a random 32 character secret if unset.
SIM_ESM_CLIENT_SECRET=''

## -------- OPTIONAL VARIABLES END -------- ##

EOF
)

echo
echo "Env file created: ${_workdir}/sim-esi.env."
echo "Ensure all required variables are set before proceeding."
