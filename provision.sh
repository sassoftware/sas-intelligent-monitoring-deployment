#!/usr/bin/env bash

# Copyright © 2025, SAS Institute Inc., Cary, NC, USA.  All Rights Reserved.
# SPDX-License-Identifier: Apache-2.0

set -e -o pipefail -o nounset

function check_files() {
  [ -f "${1}/sas-esp-esi.yaml" ] || {
    echo >&2 "ESI configuration file (${1}/sas-esp-esi.yaml) missing."
    exit 1
  }
}

function provision_cluster() {
  "${SAS_ESP_ESI_WORK_DIR}/scripts/sas-esp-esi.sh" workflow run --stage initialize
  "${SAS_ESP_ESI_WORK_DIR}/scripts/sas-esp-esi.sh" workflow run --stage provision
  "${SAS_ESP_ESI_WORK_DIR}/scripts/sas-esp-esi.sh" workflow run --stage prepare
}

SAS_ESP_ESI_WORK_DIR="$(realpath "$(dirname "${BASH_SOURCE[0]}")")"
export SAS_ESP_ESI_WORK_DIR

echo "Validating environment..."
check_files "${SAS_ESP_ESI_WORK_DIR}"

echo
echo "Provisioning and preparing cluster..."
provision_cluster
