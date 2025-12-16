#!/usr/bin/env bash

# Copyright © 2025, SAS Institute Inc., Cary, NC, USA.  All Rights Reserved.
# SPDX-License-Identifier: Apache-2.0

set -e -o pipefail -o nounset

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
}

function get_domains() {
  ESP_DOMAIN="$(kubectl --kubeconfig "${ESP_KUBECONFIG}" -n "${ESP_NS}" get ingress/keycloak-ingress -o jsonpath='{.spec.rules[0].host}')"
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

function folder_request() {
  link_count=$(curl -sk "https://${VIYA_DOMAIN}/folders" -H "Authorization: Bearer ${sl_token}" \
       | jq -r '.links | length')
  echo " - Found ${link_count} links."
}

SAS_ESP_ESI_WORK_DIR="$(realpath "$(dirname "$(dirname "${BASH_SOURCE[0]}")")")"
export SAS_ESP_ESI_WORK_DIR

set -o allexport
source "${SAS_ESP_ESI_WORK_DIR}/sim-esi.env"
set +o allexport

echo "Validating and configuring environment..."
check_files "${SAS_ESP_ESI_WORK_DIR}"
check_env

echo
echo "Enter SIM credentials:"
read -rp "  Username: " _user
read -srp "  Password: " _pass

echo
echo
echo "Performing token exchange..."
echo "  Obtaining client credentials..."
_client_id=$(kubectl --kubeconfig "${ESP_KUBECONFIG}" --namespace "${ESP_NS}" get secret oauth2-proxy-client-secret \
    --output go-template='{{ .data.OAUTH2_PROXY_CLIENT_ID | base64decode }}')
_client_secret=$(kubectl --kubeconfig "${ESP_KUBECONFIG}" --namespace "${ESP_NS}" get secret oauth2-proxy-client-secret \
    --output go-template='{{ .data.OAUTH2_PROXY_CLIENT_SECRET | base64decode }}')


echo -e "  Obtaining SIM access token for \033[0;31m${_user}\033[0m..."
kc_token=$(curl -sk "https://${ESP_DOMAIN}/keycloak/realms/sas-esp/protocol/openid-connect/token" \
    --data-urlencode "client_id=${_client_id}" --data-urlencode "client_secret=${_client_secret}" \
    -d "username=${_user}" --data-urlencode "password=${_pass}" -d "grant_type=password" \
    | jq -r '.access_token')

echo "  Exchanging for SAS Logon access token..."
ex_resp=$(curl -sk -X POST "https://${ESP_DOMAIN}/keycloak/realms/sas-esp/protocol/openid-connect/token" \
     --data-urlencode "client_id=${_client_id}" --data-urlencode "client_secret=${_client_secret}" \
     --data-urlencode "grant_type=urn:ietf:params:oauth:grant-type:token-exchange" \
     --data-urlencode "subject_token=${kc_token}" \
     --data-urlencode "requested_token_type=urn:ietf:params:oauth:token-type:access_token" \
     -d "requested_issuer=oidc")

sl_token=$(echo "${ex_resp}" | jq -r '.access_token')

echo
echo "Using SAS Logon token to access Viya /userinfo endpoint..."
_userinfo=$(curl -sk "https://${VIYA_DOMAIN}/SASLogon/userinfo" -H "Authorization: Bearer ${sl_token}")
_username=$(echo "${_userinfo}" | jq -r '.user_name')
_email=$(echo "${_userinfo}" | jq -r '.email')
echo -e "  Linked username: \033[0;31m${_username}\033[0m"
echo -e "  Linked email:    \033[0;31m${_email}\033[0m"

echo
echo "Using SAS Logon token to access SAS Folders API..."

for i in {1..5}; do
  printf "  Sending request %d/5" "${i}"
  folder_request
  sleep 1
done