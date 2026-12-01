#!/bin/bash

set -ouex pipefail

BUILD_DATE=$(date -u +%Y%m%d)
cat >> /usr/lib/os-release <<EOF2
VERSION="${TAMAMO_VERSION}.${BUILD_DATE}"
PRETTY_NAME="Tamamo OS ${TAMAMO_VERSION}"
BUILD_ID="${TAMAMO_VERSION}.${BUILD_DATE}${GIT_SHA:+.${GIT_SHA}}"
EOF2
if [[ -n "${GIT_SHA}" ]]; then
    echo "TAMAMO_COMMIT=\"${GIT_SHA}\"" >> /usr/lib/os-release
fi
