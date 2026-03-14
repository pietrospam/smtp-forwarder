#!/usr/bin/env bash
# healthcheck.sh — Verifica que los servicios críticos estén respondiendo.
# Retorna 0 (healthy) o 1 (unhealthy).

SMTP_PORT="${SMTP_PORT:-25}"

# ── Verificar que Postfix está escuchando en el puerto SMTP ──────────────────
if ! nc -z -w 3 127.0.0.1 "${SMTP_PORT}"; then
    echo "UNHEALTHY: Postfix no responde en puerto ${SMTP_PORT}" >&2
    exit 1
fi

# ── Verificar que spamd está respondiendo ───────────────────────────────────
if ! echo "" | spamc -R 2>/dev/null | grep -q "^Spam:" 2>/dev/null; then
    # spamd puede tardar en arrancar; verificación más permisiva
    if ! spamc -p 783 -x 2>/dev/null < /dev/null; then
        echo "UNHEALTHY: spamd no responde" >&2
        exit 1
    fi
fi

echo "HEALTHY: Postfix escuchando en :${SMTP_PORT}, spamd OK"
exit 0
