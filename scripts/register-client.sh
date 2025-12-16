#!/usr/bin/env bash

# Copyright © 2025, SAS Institute Inc., Cary, NC, USA.  All Rights Reserved.
# SPDX-License-Identifier: Apache-2.0

set -e -o pipefail

function check_files() {
  _esp_kubeconfig="${1}/kubeconfig.yaml"
  if [ ! -f "${_esp_kubeconfig}" ]; then
      echo >&2 "ESP cluster kubeconfig must exist as '${_esp_kubeconfig}'."
      exit 1
  fi

  _viya_kubeconfig="${VIYA_KUBECONFIG:-${_esp_kubeconfig}}"
  if [ ! -f "${_viya_kubeconfig}" ]; then
        echo >&2 "Viya cluster kubeconfig '${_viya_kubeconfig}' does not exist."
        exit 1
  fi
}

function create_secret() {
  envsubst < "${1}/templates/viya-client-secret.yaml.tmpl" | kubectl --kubeconfig "${ESP_KUBECONFIG}" --namespace "${ESP_NS}" apply -f -
}

function check_env() {
  [ -n "${ESP_NS}" ] || {
      echo >&2 "Required environment variable unset: ESP_NS"
      exit 1
  }

  [ -n "${VIYA_NS}" ] || {
      echo >&2 "Required environment variable unset: VIYA_NS"
      exit 1
  }

  export ESP_KUBECONFIG="${SAS_ESP_ESI_WORK_DIR}/kubeconfig.yaml"

  VIYA_KUBECONFIG="${VIYA_KUBECONFIG:-${ESP_KUBECONFIG}}"
  export VIYA_KUBECONFIG

  get_domains

  VIYA_CLIENT_ID="${VIYA_CLIENT_ID:-simclient}"
  export VIYA_CLIENT_ID

  # Generate random 32 character client secret if unset.
  VIYA_CLIENT_SECRET="${VIYA_CLIENT_SECRET:-$(head -c 24 /dev/urandom | base64 -w 0)}"
  export VIYA_CLIENT_SECRET
}

function restart_sim_server() {
  kubectl --kubeconfig "${ESP_KUBECONFIG}" -n "${ESP_NS}" rollout restart deployment/sas-sim-server
}

function get_domains() {
  ESP_DOMAIN="$(kubectl --kubeconfig "${ESP_KUBECONFIG}" -n "${ESP_NS}" get ingress/sas-sim-server -o jsonpath='{.spec.rules[0].host}')"
  if [ -z "${ESP_DOMAIN}" ]; then
    echo >&2 "Failed to determine ESP domain name"
    exit 1
  fi
  export ESP_DOMAIN

  VIYA_DOMAIN="$(kubectl --kubeconfig "${VIYA_KUBECONFIG}" -n "${VIYA_NS}" get ingress/sas-logon-app -o jsonpath='{.spec.rules[0].host}')"
  if [ -z "${VIYA_DOMAIN}" ]; then
      echo >&2 "Failed to determine Viya domain name"
      exit 1
  fi
  export VIYA_DOMAIN
}

function fetch_consul_token () {
    _token=$(kubectl --kubeconfig "${VIYA_KUBECONFIG}" -n "${VIYA_NS}" get secret sas-consul-client -o go-template='{{ .data.CONSUL_TOKEN | base64decode}}')

    echo "${_token}"
}

function fetch_saslogon_token () {
    _token=$(fetch_consul_token)
    _resp=$(curl -sk -X POST "https://${VIYA_DOMAIN}/SASLogon/oauth/clients/consul?callback=false&serviceId=app" -H "X-Consul-Token: ${_token}")

    echo "${_resp}" | jq -r '.access_token'
}

function register_oauth_client () {
    _token="$(fetch_saslogon_token)"

    _body='{
        "scope": ["*"],
        "client_id": "'"${VIYA_CLIENT_ID}"'",
        "client_secret": "'"${VIYA_CLIENT_SECRET}"'",
        "authorized_grant_types": ["client_credentials"],
        "autoapprove": ["true"],
        "name": "SIM Server"
    }'

    _resp=$(curl -sk -X POST "https://${VIYA_DOMAIN}/SASLogon/oauth/clients" \
        -H 'Content-Type: application/json' \
        -H "Authorization: Bearer ${_token}" \
        -d "${_body}")

    regex_error="error"
    if [[ "${_resp}" =~ $regex_error ]]; then
       error=$(echo "${_resp}" | jq -r '.error')
       error_description=$(echo "${_resp}" | jq -r '.error_description')
       echo >&2 "Failed to register OAuth client for SIM"
       echo >&2 "${error}: ${error_description}"
       exit 1
    else
       echo "Registered OAuth client for SIM"
    fi

}

SAS_ESP_ESI_WORK_DIR="$(realpath "$(dirname "$(dirname "${BASH_SOURCE[0]}")")")"
export SAS_ESP_ESI_WORK_DIR

set -o allexport
source "${SAS_ESP_ESI_WORK_DIR}/sim-esi.env"
set +o allexport

echo "Validating and configuring environment..."
check_files "${SAS_ESP_ESI_WORK_DIR}"
check_env

echo "Registering client with SAS Logon..."
register_oauth_client

echo "Creating Viya client credentials secret..."
create_secret "${SAS_ESP_ESI_WORK_DIR}"

echo "Restarting SIM server..."
restart_sim_server
