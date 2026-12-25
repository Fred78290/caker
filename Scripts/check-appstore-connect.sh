#!/bin/bash
export SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
export ENV_FILE="${PROJECT_ROOT}/.env"

source "${ENV_FILE}"

mkdir -p ~/.appstoreconnect/private_keys
printf '%s' "${APP_STORE_CONNECT_API_KEY_P8_BASE64}" | base64 --decode \
> ~/.appstoreconnect/private_keys/AuthKey_${APP_STORE_CONNECT_API_KEY_ID}.p8
chmod 600 ~/.appstoreconnect/private_keys/AuthKey_${APP_STORE_CONNECT_API_KEY_ID}.p8

set -x

xcrun altool --list-apps \
	--api-key "${APP_STORE_CONNECT_API_KEY_ID}" \
	--api-issuer "${APP_STORE_CONNECT_API_KEY_ISSUER_ID}" \
	--p8-file-path "${HOME}/.appstoreconnect/private_keys/AuthKey_${APP_STORE_CONNECT_API_KEY_ID}.p8"