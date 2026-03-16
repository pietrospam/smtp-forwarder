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
echo "==> [entrypoint] Generando /etc/postfix/sender_access (remitentes: ${ALLOWED_SENDER})..."
# El template contiene solo comentarios.
# Aquí generamos el mapa real con todos los remitentes permitidos.
cp /etc/postfix/sender_access.tpl /etc/postfix/sender_access
IFS=',' read -ra _SENDERS <<< "${ALLOWED_SENDER}"
for _sender in "${_SENDERS[@]}"; do
    _sender_trimmed=$(echo "${_sender}" | xargs)
    if [[ -n "${_sender_trimmed}" ]]; then
        echo "${_sender_trimmed}    OK" >> /etc/postfix/sender_access
    fi
done

# Compilar mapa hash de sender_access
postmap /etc/postfix/sender_access
echo "==> [entrypoint] sender_access compilado."

# ─── Generar archivo de entorno para forwarder-wrapper.sh ───────────────────
# Postfix limpia el entorno antes de ejecutar procesos pipe.
# El wrapper script lee estas vars desde este archivo.
echo "==> [entrypoint] Generando /etc/forwarder.env..."
cat > /etc/forwarder.env <<EOF
export API_URL="${API_URL}"
export API_TOKEN="${API_TOKEN:-}"
export API_TIMEOUT="${API_TIMEOUT:-10}"
export API_RETRY_COUNT="${API_RETRY_COUNT:-3}"
export API_RETRY_DELAY="${API_RETRY_DELAY:-5}"
export SPAM_THRESHOLD="${SPAM_THRESHOLD:-5.0}"
export MAILPIT_HOST="${MAILPIT_HOST:-mailpit}"
export MAILPIT_PORT="${MAILPIT_PORT:-1025}"
EOF
chmod 640 /etc/forwarder.env
chown root:forwarder /etc/forwarder.env
echo "==> [entrypoint] /etc/forwarder.env generado."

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
chmod +x /usr/local/bin/forwarder.py /usr/local/bin/forwarder-wrapper.sh

# ─── Iniciar supervisord como PID 1 ──────────────────────────────────────────
echo "==> [entrypoint] Configuración completa. Iniciando supervisord..."
exec /usr/bin/supervisord -n -c /etc/supervisor/supervisord.conf
