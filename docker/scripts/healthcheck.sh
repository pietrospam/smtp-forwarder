#!/usr/bin/env bash
# healthcheck.sh — Verifica que los servicios críticos estén respondiendo.
# Retorna 0 (healthy) o 1 (unhealthy).

SMTP_PORT="${SMTP_PORT:-25}"

# ── Verificar que Postfix está escuchando en el puerto SMTP ──────────────────
if ! nc -z -w 3 127.0.0.1 "${SMTP_PORT}"; then
    echo "UNHEALTHY: Postfix no responde en puerto ${SMTP_PORT}" >&2
    exit 1
fi

# ── Verificar que spamd está respondiendo (puerto 783) ─────────────────────
if ! nc -z -w 3 127.0.0.1 783; then
    echo "UNHEALTHY: spamd no responde en puerto 783" >&2
    exit 1
fi

echo "HEALTHY: Postfix escuchando en :${SMTP_PORT}, spamd OK"
exit 0
