#!/usr/bin/env bash

# Copyright © 2025, SAS Institute Inc., Cary, NC, USA.  All Rights Reserved.
# SPDX-License-Identifier: Apache-2.0

_dirs=(./deploy/base/ ./terraform/ ./iac/)
_toolDirs=(./bin/)
_cacheDirs=(./.azure/ ./.cache/ ./.kube/ ./.terraform.d/)
_files=(output-*.log ./deploy/aio-*)
_all=0

targets=()
assumeYes=0

function usage() {
  echo "
Usage: clean.sh [options]

Options:

  -a    Delete all generated files and directories.
  -c    Delete cache directories. This will require re-authentication with, e.g., Azure.
  -d    Delete created non-cache (manifest and IaC) directories.
  -f    Delete log files and resource manifests.
  -t    Delete third-party tool subdirectory.
  -y    Do not prompt for confirmation before deletion.
  -h    Print this message and exit.
"
}

while getopts "acdftyh" OPT; do
  case "${OPT}" in
  a)
    _all=1
    targets=("${_cacheDirs[@]}" "${_dirs[@]}" "${_toolDirs[@]}" "${_files[@]}")
    ;;
  c)
    [ ${_all} -eq 0 ] && targets+=("${_cacheDirs[@]}")
    ;;
  d)
    [ ${_all} -eq 0 ] && targets+=("${_dirs[@]}")
    ;;
  f)
    [ ${_all} -eq 0 ] && targets+=("${_files[@]}")
    ;;
  t)
    [ ${_all} -eq 0 ] && targets+=("${_toolDirs[@]}")
    ;;
  y)
    assumeYes=1
    ;;
  h)
    usage
    exit 0
    ;;
  ?)
    usage
    exit 1
    ;;
  esac
done

if [ ${OPTIND} -eq 1 ]; then
  echo >&2 "ERR: No options provided."
  usage
  exit 1
fi

if [ ${assumeYes} -ne 1 ]; then
  echo "Targets to be deleted: ${targets[*]}"
  read -rp "This cannot be undone. Continue? (y/[n]): " doDelete
  if [[ "${doDelete}" != [yY] ]]; then
    exit 1
  fi
fi

rm -rf "${targets[@]}"
