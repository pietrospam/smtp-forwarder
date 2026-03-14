#!/bin/bash
# forwarder-wrapper.sh — Carga variables de entorno y ejecuta forwarder.py
# Necesario porque Postfix limpia su entorno al iniciar procesos pipe.
# El entrypoint genera /etc/forwarder.env con las vars necesarias.
set -euo pipefail

ENV_FILE="/etc/forwarder.env"

if [[ -f "${ENV_FILE}" ]]; then
    # shellcheck source=/dev/null
    source "${ENV_FILE}"
else
    echo "ERROR: ${ENV_FILE} no encontrado. Verifique entrypoint.sh" >&2
    exit 1
fi

exec /usr/local/bin/forwarder.py "$@"
