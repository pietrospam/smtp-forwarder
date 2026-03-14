#!/usr/bin/env bash
# entrypoint.sh — Inicialización del contenedor smtp-forwarder
# Ejecuta los pasos de configuración y entrega el control a supervisord.
set -euo pipefail

echo "==> [entrypoint] Iniciando smtp-forwarder..."

# ─── Validar variables requeridas ────────────────────────────────────────────
required_vars=(SMTP_DOMAIN ALLOWED_SENDER API_URL)
for var in "${required_vars[@]}"; do
    if [[ -z "${!var:-}" ]]; then
        echo "ERROR: Variable de entorno requerida no definida: ${var}" >&2
        exit 1
    fi
done
echo "==> [entrypoint] Variables requeridas verificadas."

# ─── Generar main.cf desde plantilla ─────────────────────────────────────────
echo "==> [entrypoint] Generando /etc/postfix/main.cf..."
envsubst '${SMTP_DOMAIN}' \
    < /etc/postfix/main.cf.tpl \
    > /etc/postfix/main.cf

# ─── Copiar master.cf (no requiere envsubst: solo usa macros de Postfix) ──────
echo "==> [entrypoint] Instalando /etc/postfix/master.cf..."
cp /etc/postfix/master.cf.tpl /etc/postfix/master.cf

# ─── Generar sender_access desde plantilla ───────────────────────────────────
echo "==> [entrypoint] Generando /etc/postfix/sender_access (remitente: ${ALLOWED_SENDER})..."
envsubst '${ALLOWED_SENDER}' \
    < /etc/postfix/sender_access.tpl \
    > /etc/postfix/sender_access

# Compilar mapa hash de sender_access
postmap /etc/postfix/sender_access
echo "==> [entrypoint] sender_access compilado."

# ─── Configurar SpamAssassin con SPAM_THRESHOLD ───────────────────────────────
THRESHOLD="${SPAM_THRESHOLD:-5.0}"
echo "==> [entrypoint] Configurando SpamAssassin required_score=${THRESHOLD}..."
sed -i "s/^required_score.*/required_score          ${THRESHOLD}/" \
    /etc/spamassassin/local.cf

# ─── Configurar permisos de Postfix ──────────────────────────────────────────
echo "==> [entrypoint] Configurando permisos de Postfix..."
# Postfix necesita que su directorio de cola tenga la estructura correcta
postfix check 2>/dev/null || true

# ─── Asegurar que el usuario forwarder puede leer el binary ──────────────────
chmod +x /usr/local/bin/forwarder.py

# ─── Iniciar supervisord como PID 1 ──────────────────────────────────────────
echo "==> [entrypoint] Configuración completa. Iniciando supervisord..."
exec /usr/bin/supervisord -n -c /etc/supervisor/supervisord.conf
