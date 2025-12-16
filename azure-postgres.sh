#!/usr/bin/env bash

# Copyright © 2025, SAS Institute Inc., Cary, NC, USA.  All Rights Reserved.
# SPDX-License-Identifier: Apache-2.0

set -e -o pipefail

function check_env() {
  [ -n "${RESOURCE_PREFIX}" ] || {
    echo >&2 "Required environment variable unset: RESOURCE_PREFIX"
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

  [ -n "${SIM_ESI_AZURE_SUBSCRIPTION}" ] || {
    echo >&2 "Required environment variable unset: SIM_ESI_AZURE_SUBSCRIPTION"
    exit 1
  }

  [ -n "${SIM_ESI_AZURE_REGION}" ] || {
    echo >&2 "Required environment variable unset: SIM_ESI_AZURE_REGION"
    exit 1
  }

  [ -n "${SIM_ESI_POSTGRES_SKU}" ] || {
    echo >&2 "Required environment variable unset: SIM_ESI_POSTGRES_SKU"
    exit 1
  }

  [ -n "${SIM_ESI_POSTGRES_TIER}" ] || {
    echo >&2 "Required environment variable unset: SIM_ESI_POSTGRES_TIER"
    exit 1
  }
}

function pg_firewall_rule_create_or_update() {
  ruleName="${1}"
  ipStart="${2}"
  ipEnd="${3}"

  mode=''

  # Determine whether we're creating or updating a firewall rule.
  if ! az postgres flexible-server firewall-rule show \
      --name "${RESOURCE_PREFIX}-postgres"            \
      --rule-name "${RESOURCE_PREFIX}-${ruleName}"    \
      --resource-group "${RESOURCE_PREFIX}-rg"        \
      --subscription "${SIM_ESI_AZURE_SUBSCRIPTION}"  \
      &>/dev/null; then
    mode='create'
  else
    mode='update'
  fi

  # Create or update firewall rule to allow access from AKS
  # cluster public IP.
  echo "Enabling firewall rule ${RESOURCE_PREFIX}-${ruleName} (mode: ${mode})"
  az postgres flexible-server firewall-rule "${mode}" \
    --name "${RESOURCE_PREFIX}-postgres"              \
    --rule-name "${RESOURCE_PREFIX}-${ruleName}"      \
    --resource-group "${RESOURCE_PREFIX}-rg"          \
    --subscription "${SIM_ESI_AZURE_SUBSCRIPTION}"    \
    --start-ip-address "${ipStart}"                   \
    --end-ip-address "${ipEnd}" --output none
}

# Check if PostgreSQL server already exists, creating it
# if not.
function maybe_create_managed_postgres() {
  if az postgres flexible-server show \
        --name "${RESOURCE_PREFIX}-postgres"            \
        --resource-group "${RESOURCE_PREFIX}-rg"        \
        --subscription "${SIM_ESI_AZURE_SUBSCRIPTION}"  \
        &>/dev/null; then
    echo "Managed PostgreSQL server ${RESOURCE_PREFIX}-postgres appears to exist..."
  else
    echo "Creating managed PostgreSQL server: ${RESOURCE_PREFIX}-postgres"
    az postgres flexible-server create \
      --name "${RESOURCE_PREFIX}-postgres"            \
      --resource-group "${RESOURCE_PREFIX}-rg"        \
      --location "${SIM_ESI_AZURE_REGION}"            \
      --sku-name "${SIM_ESI_POSTGRES_SKU}"            \
      --tier "${SIM_ESI_POSTGRES_TIER}"               \
      --version "16"                                  \
      --subscription "${SIM_ESI_AZURE_SUBSCRIPTION}"  \
      --admin-user "${PG_ADMIN_USER}"                 \
      --admin-password "${PG_ADMIN_PASS}"             \
      --public-access "None"                          \
      --yes --output none
  fi
}

# The following assumes network profile uses LoadBalancer
# of SKU 'standard' and outboundType 'loadBalancer'.
function get_aks_public_ips() {
  publicIPs=()

  ipResources=$(az aks show --resource-group "${RESOURCE_PREFIX}-rg" \
    --name "${RESOURCE_PREFIX}-aks" --subscription "${SIM_ESI_AZURE_SUBSCRIPTION}" \
    --query networkProfile.loadBalancerProfile.effectiveOutboundIPs[].id --output tsv)

  while read -r line; do
    publicIPs+=("${line}")
  done <<< "${ipResources}"

  az network public-ip show --ids "${publicIPs[*]}" --query ipAddress -o tsv
}

# Create or update PostgreSQL firewall rules to allow access
# from effective public IP addresses of AKS cluster.
function enable_firewall_rules() {
  ipAddresses=$(get_aks_public_ips)
  declare -i idx=0
  while read -r line; do
    pg_firewall_rule_create_or_update "allow-aks-${idx}" "${line}" "${line}"
    idx+=1
  done <<< "${ipAddresses}"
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

maybe_create_managed_postgres
enable_firewall_rules
