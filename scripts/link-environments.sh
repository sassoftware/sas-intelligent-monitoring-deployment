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
  envsubst < "${1}/templates/auth-link/keycloak-client-secret.yaml.tmpl" | kubectl --kubeconfig "${ESP_KUBECONFIG}" --namespace "${ESP_NS}" apply -f -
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

  if ! kubectl --kubeconfig "${ESP_KUBECONFIG}" --namespace "${ESP_NS}" get secret keycloak-viya-secret &>/dev/null; then
    KEYCLOAK_CLIENT_ID="${KEYCLOAK_CLIENT_ID:-keycloak-client}"
    # Generate random 32 character client secret if unset.
    KEYCLOAK_CLIENT_SECRET="${KEYCLOAK_CLIENT_SECRET:-$(head -c 24 /dev/urandom | base64 -w 0)}"
  else
    KEYCLOAK_CLIENT_ID=$(kubectl --kubeconfig "${ESP_KUBECONFIG}" --namespace "${ESP_NS}" get secret keycloak-viya-secret \
          --output go-template='{{ .data.KEYCLOAK_CLIENT_ID | base64decode }}')
    KEYCLOAK_CLIENT_SECRET=$(kubectl --kubeconfig "${ESP_KUBECONFIG}" --namespace "${ESP_NS}" get secret keycloak-viya-secret \
        --output go-template='{{ .data.KEYCLOAK_CLIENT_SECRET | base64decode }}')
  fi

  export KEYCLOAK_CLIENT_ID
  export KEYCLOAK_CLIENT_SECRET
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

function fetch_consul_token () {
    _token=$(kubectl --kubeconfig "${VIYA_KUBECONFIG}" -n "${VIYA_NS}" get secret sas-consul-client -o go-template='{{ .data.CONSUL_TOKEN | base64decode}}')

    echo "${_token}"
}

function fetch_saslogon_token () {
    _token=$(fetch_consul_token)
    _resp=$(curl -sk -X POST "https://${VIYA_DOMAIN}/SASLogon/oauth/clients/consul?callback=false&serviceId=app" -H "X-Consul-Token: ${_token}")

    echo "${_resp}" | jq -r '.access_token'
}

function get_csp_domains() {
  # Convert space-delimited string to lines, deduplicate,
  # and convert back to space-delimited string.
  echo "${@}" | tr ' ' '\n' | sort | uniq | tr '\n' ' '
}

function build_csp() {
  _csp="${1}"
  _current="$(echo "${_csp}" | sed 's|.*; form-action ||g' | sed 's|;.*||g')"
  _begin="$(echo "${_csp}" | sed 's|; form-action.*;||g')"
  _vals="$(get_csp_domains "${_current}" "${@:2}")"
  printf '%s; form-action %s;' "${_begin}" "${_vals}"
}

function patch_saslogon_csp() {
  _current_csp="$(kubectl --kubeconfig "${VIYA_KUBECONFIG}" \
              --namespace "${VIYA_NS}" get deployment sas-logon-app \
              --output jsonpath="{.spec.template.spec.containers[0].env[?(.name == 'SAS_COMMONS_WEB_SECURITY_CONTENTSECURITYPOLICY')].value}")"

  if [ -z "${_current_csp}" ]; then
    # CSP env var unset. Use patch to add it.
    _csp_value="default-src 'self'; style-src 'self'; font-src 'self' data:; frame-ancestors 'self'; form-action 'self' ${ESP_DOMAIN};"
  elif [[ "${_current_csp}" == *"${ESP_DOMAIN}"* ]]; then
    # CSP already contains target domain. Skip.
    echo "  SAS Logon CSP already patched - skipping."
    return
  else
    # CSP env var set. Parse and extend.
    _csp_value="$(build_csp "${_current_csp}" "${ESP_DOMAIN}")"
  fi

  export SAS_LOGON_CSP="${_csp_value}"
  # shellcheck disable=SC2016 # deliberate use of literal string.
  _patch="$(envsubst '$SAS_LOGON_CSP' < "${SAS_ESP_ESI_WORK_DIR}/templates/auth-link/saslogon-patch.yaml")"

  kubectl --kubeconfig "${VIYA_KUBECONFIG}" --namespace "${VIYA_NS}" \
          patch deployment sas-logon-app --type='strategic' \
          --patch="${_patch}" &>/dev/null
}

function check_keycloak_args() {
  _keycloak_args=$(kubectl --kubeconfig "${ESP_KUBECONFIG}" --namespace "${ESP_NS}" get deployment keycloak-deployment \
      --output json | jq -r '.spec.template.spec.containers[] | select(.name == "app") | .args[]')

  expected=$#
  matches=0

  for arg in "${@}"; do
    if [[ "${_keycloak_args}" == *"${arg}"* ]]; then
      matches=$((matches + 1))
    fi
  done

  if [ "${matches}" -ne "${expected}" ]; then
    return 1
  fi

  return 0
}

function patch_keycloak_deployment() {
  if check_keycloak_args "token-exchange" "admin-fine-grained-authz:v1"; then
    echo "  Keycloak deployment already patched - skipping."
    return
  fi

  _patch="$(envsubst < "${SAS_ESP_ESI_WORK_DIR}/templates/auth-link/keycloak-patch.json")"
  kubectl --kubeconfig "${ESP_KUBECONFIG}" --namespace "${ESP_NS}" \
    patch deployment keycloak-deployment --type='json' \
    --patch="${_patch}" &>/dev/null

  echo "  Waiting for Keycloak to restart..."
  if ! kubectl --kubeconfig "${ESP_KUBECONFIG}" --namespace "${ESP_NS}" \
    wait --for=condition=Ready pod -l app.kubernetes.io/name=keycloak --timeout=10m &>/dev/null
  then
    echo >&2 "Keycloak failed to restart within 10 minutes"
    exit 1
  fi
}

function get_keycloak_admin_token() {
  _admin_user=$(kubectl --kubeconfig "${ESP_KUBECONFIG}" --namespace "${ESP_NS}" get secret keycloak-admin-secret \
      --output go-template='{{ .data.username | base64decode }}')
  _admin_pass=$(kubectl --kubeconfig "${ESP_KUBECONFIG}" --namespace "${ESP_NS}" get secret keycloak-admin-secret \
      --output go-template='{{ .data.password | base64decode }}')

  kc_token=$(curl -sk -X POST "https://${ESP_DOMAIN}/keycloak/realms/master/protocol/openid-connect/token" \
      --data-urlencode "username=${_admin_user}" --data-urlencode "password=${_admin_pass}" \
      -d "grant_type=password" -d "client_id=admin-cli" \
      | jq -r '.access_token')

  echo "${kc_token}"
}

function get_ingress_certs() {
  _kubeconfig="${1}"
  _namespace="${2}"
  _source="${3}"

  _ingress_secret="$(kubectl --kubeconfig "${_kubeconfig}" --namespace "${_namespace}" \
      get ingress "${_source}" --output go-template='{{(index .spec.tls 0).secretName}}')"
  if [[ -z "${_ingress_secret}" ]] || [[ "${_ingress_secret}" == *"<no value>"* ]]; then
    echo >&2 "Failed to determine ingress secret name"
    exit 1
  fi

  _ingress_certs="$(kubectl --kubeconfig "${_kubeconfig}" --namespace "${_namespace}" \
      get secret "${_ingress_secret}"  --output go-template='{{index .data "tls.crt" | base64decode}}')"
  if [ -z "${_ingress_certs}" ]; then
      echo >&2 "Failed to fetch ingress certificates"
      exit 1
  fi

  echo "${_ingress_certs}"
}

function copy_truststore() {
  if [ ! -f ./trustedcerts.pem ]; then
    touch ./trustedcerts.pem
  fi

  echo "  Viya to working directory..."
  get_ingress_certs "${VIYA_KUBECONFIG}" "${VIYA_NS}" sas-logon-app > ./trustedcerts.pem
  echo "  ESP to working directory..."
  get_ingress_certs "${ESP_KUBECONFIG}" "${ESP_NS}" keycloak-ingress >> ./trustedcerts.pem

  echo "  Working directory to ESP Standalone..."
  _esp_ccs_pod=$(kubectl --kubeconfig "${ESP_KUBECONFIG}" --namespace "${ESP_NS}" get pods --output name | grep '^pod/sas-esp-ccs' | sed 's|^pod\/||')
  kubectl --kubeconfig "${ESP_KUBECONFIG}" --namespace "${ESP_NS}" \
      cp trustedcerts.pem "${_esp_ccs_pod}:/mnt/data/trustedcerts.pem" &>/dev/null
}

function register_saslogon_provider() {
  kc_token="$(get_keycloak_admin_token)"
  _body="$(envsubst < "${SAS_ESP_ESI_WORK_DIR}/templates/auth-link/saslogon-idp.json")"

  # Check if provider already exists. HEAD will return 200 if client exists, otherwise 404.
  _exists_check="$(curl -sk --head "https://${ESP_DOMAIN}/keycloak/admin/realms/sas-esp/identity-provider/instances/oidc" \
                   -w "%{http_code}" -o /dev/null -H "Authorization: Bearer ${kc_token}")"

  if [ "${_exists_check}" == "200" ]; then
    # Provider already registered, update it.
    curl -sk -X PUT "https://${ESP_DOMAIN}/keycloak/admin/realms/sas-esp/identity-provider/instances/oidc" \
        -H "Authorization: Bearer ${kc_token}" -H "Content-Type: application/json" \
        --data "${_body}"
  else
    # Provider not registered, create it.
    curl -sk -X POST "https://${ESP_DOMAIN}/keycloak/admin/realms/sas-esp/identity-provider/instances" \
        -H "Authorization: Bearer ${kc_token}" -H "Content-Type: application/json" \
        --data "${_body}"
  fi

}

function register_keycloak_client() {
  _token="$(fetch_saslogon_token)"

  _body=$(cat <<EOF
{
  "scope": ["openid", "uaa.user", "*"],
  "client_id": "${KEYCLOAK_CLIENT_ID}",
  "client_secret": "${KEYCLOAK_CLIENT_SECRET}",
  "authorized_grant_types": ["authorization_code"],
  "redirect_uri": ["https://${ESP_DOMAIN}/keycloak/realms/sas-esp/broker/oidc/endpoint"],
  "autoapprove": ["true"],
  "name": "Keycloak"
}
EOF
)

  # Check if client already exists. HEAD will return 200 if client exists, otherwise 404.
  _client_check="$(curl -sk --head "https://${VIYA_DOMAIN}/SASLogon/oauth/clients/${KEYCLOAK_CLIENT_ID}" \
                   -w "%{http_code}" -o /dev/null -H "Authorization: Bearer ${_token}")"

  if [ "${_client_check}" == "200" ]; then
    # Client already registered, update it.
    _resp=$(curl -sk -X PUT "https://${VIYA_DOMAIN}/SASLogon/oauth/clients/${KEYCLOAK_CLIENT_ID}" \
          -H 'Content-Type: application/json' \
          -H "Authorization: Bearer ${_token}" \
          -d "${_body}")
    curl -sk -X PUT "https://${VIYA_DOMAIN}/SASLogon/oauth/clients/${KEYCLOAK_CLIENT_ID}/secret" \
        -H "Authorization: Bearer ${_token}" -H "Content-Type: application/json" \
        -d "{\"clientId\":\"${KEYCLOAK_CLIENT_ID}\",\"secret\":\"${KEYCLOAK_CLIENT_SECRET}\"}" &>/dev/null
  else
    # Client not registered, create it.
    _resp=$(curl -sk -X POST "https://${VIYA_DOMAIN}/SASLogon/oauth/clients" \
          -H 'Content-Type: application/json' \
          -H "Authorization: Bearer ${_token}" \
          -d "${_body}")
  fi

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

function enable_token_exchange() {
  kc_token="$(get_keycloak_admin_token)"

  echo "  Fetching client UUIDs..."
  _client_resp=$(curl -sk "https://${ESP_DOMAIN}/keycloak/admin/realms/sas-esp/clients" -H "Authorization: Bearer ${kc_token}")
  _proxy_id=$(echo "${_client_resp}" | jq -r 'map(select(.clientId == "sas-esp-oauth2-proxy")) | .[0].id')
  _mgmt_id=$(echo "${_client_resp}" | jq -r 'map(select(.clientId == "realm-management")) | .[0].id')

  echo "  Enabling fine-grained permissions..."
  _perm_resp=$(curl -sk -X PUT "https://${ESP_DOMAIN}/keycloak/admin/realms/sas-esp/identity-provider/instances/oidc/management/permissions" \
    -H "Authorization: Bearer ${kc_token}" -H "Content-Type: application/json" -d '{"enabled":true}')
  _exch_id=$(echo "${_perm_resp}" | jq -r '.scopePermissions."token-exchange"')

  _policy_payload=$(cat <<EOF
{
  "clients":["${_proxy_id}"],
  "logic":"POSITIVE",
  "name":"esp-exchange-policy",
  "description":""
}
EOF
)

  # Check if policy exists.
  _check_resp="$(curl -sk -X GET "https://${ESP_DOMAIN}/keycloak/admin/realms/sas-esp/clients/${_mgmt_id}/authz/resource-server/policy/client" \
    -H "Authorization: Bearer ${kc_token}")"
  _policy_id=$(echo "${_check_resp}" | jq -r '.[] | select(.name == "esp-exchange-policy") | .id')

  if [ -z "${_policy_id}" ]; then
    echo "  Creating policy..."
    _policy_resp=$(curl -sk -X POST "https://${ESP_DOMAIN}/keycloak/admin/realms/sas-esp/clients/${_mgmt_id}/authz/resource-server/policy/client" \
      -H "Authorization: Bearer ${kc_token}" -H "Content-Type: application/json" --data "${_policy_payload}")
    _policy_id=$(echo "${_policy_resp}" | jq -r '.id')
  fi

  echo "  Getting policy name..."
  _pol_resp=$(curl -sk "https://${ESP_DOMAIN}/keycloak/admin/realms/sas-esp/clients/${_mgmt_id}/authz/resource-server/policy/${_exch_id}/resources" \
    -H "Authorization: Bearer ${kc_token}")
  _pol_name=$(echo "${_pol_resp}" | jq -r '.[0].name')
  _pol_id=$(echo "${_pol_resp}" | jq -r '.[0]._id')

  echo "  Getting resources..."
  _res_resp=$(curl -sk "https://${ESP_DOMAIN}/keycloak/admin/realms/sas-esp/clients/${_mgmt_id}/authz/resource-server/resource?first=0&max=10&permission=false" \
    -H "Authorization: Bearer ${kc_token}" | jq -r ".[] | select(.name == \"${_pol_name}\")")
  _scope_id=$(echo "${_res_resp}" | jq -r '.scopes[] | select(.name == "token-exchange") | .id')

  final_payload=$(cat <<EOF
{
  "id":"${_exch_id}",
  "name":"token-exchange.permission.${_pol_name/.resource/}",
  "type":"scope",
  "logic":"POSITIVE",
  "decisionStrategy":"UNANIMOUS",
  "resources":["${_pol_id}"],
  "policies":["${_policy_id}"],
  "scopes":["${_scope_id}"],
  "description":""
  }
EOF
)

  echo "  Creating token exchange permission..."
  _policy_resp=$(curl -sk -X PUT "https://${ESP_DOMAIN}/keycloak/admin/realms/sas-esp/clients/${_mgmt_id}/authz/resource-server/permission/scope/${_exch_id}" \
    -H "Authorization: Bearer ${kc_token}" -H "Content-Type: application/json" --data "${final_payload}")
}

SAS_ESP_ESI_WORK_DIR="$(realpath "$(dirname "$(dirname "${BASH_SOURCE[0]}")")")"
export SAS_ESP_ESI_WORK_DIR

set -o allexport
source "${SAS_ESP_ESI_WORK_DIR}/sim-esi.env"
set +o allexport

echo "Validating and configuring environment..."
check_files "${SAS_ESP_ESI_WORK_DIR}"
check_env

echo "Registering Keycloak client with SAS Logon..."
register_keycloak_client

echo "Creating Keycloak client credentials secret..."
create_secret "${SAS_ESP_ESI_WORK_DIR}"

echo "Patching SAS Logon CSP..."
patch_saslogon_csp

echo "Copying trusted certificates..."
copy_truststore

echo "Patching Keycloak deployment..."
patch_keycloak_deployment

echo "Registering SAS Logon as external IdP..."
register_saslogon_provider

echo "Enabling token exchange..."
enable_token_exchange

cat <<EOF

SIM accounts can now be linked to SAS Logon via the account panel:

  https://${ESP_DOMAIN}/keycloak/realms/sas-esp/account

EOF
