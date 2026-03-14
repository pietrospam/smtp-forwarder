FROM debian:bookworm-slim

LABEL maintainer="smtp-forwarder"
LABEL description="SMTP gateway with SpamAssassin filtering and HTTP POST forwarding"

# Evitar prompts interactivos durante la instalación
ENV DEBIAN_FRONTEND=noninteractive

# Instalar paquetes necesarios
RUN apt-get update && apt-get install -y --no-install-recommends \
    postfix \
    postfix-pcre \
    spamassassin \
    spamd \
    spamc \
    python3 \
    python3-pip \
    supervisor \
    netcat-openbsd \
    gettext-base \
    rsyslog \
    ca-certificates \
    curl \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

# Actualizar reglas de SpamAssassin
RUN sa-update --no-gpg || true

# Crear usuario sin privilegios para el forwarder
RUN groupadd -r forwarder && useradd -r -g forwarder -s /usr/sbin/nologin forwarder

# Crear usuario spamd si no existe
RUN id -u debian-spamd 2>/dev/null || useradd -r -s /usr/sbin/nologin debian-spamd

# Copiar configuraciones de Postfix (plantillas)
COPY postfix/main.cf.tpl /etc/postfix/main.cf.tpl
COPY postfix/master.cf.tpl /etc/postfix/master.cf.tpl
COPY postfix/sender_access.tpl /etc/postfix/sender_access.tpl

# Copiar configuración de SpamAssassin
COPY spamassassin/local.cf /etc/spamassassin/local.cf

# Copiar el forwarder Python y su wrapper
COPY forwarder/forwarder.py /usr/local/bin/forwarder.py
COPY forwarder/forwarder-wrapper.sh /usr/local/bin/forwarder-wrapper.sh
COPY forwarder/requirements.txt /tmp/requirements.txt
RUN pip3 install --no-cache-dir --break-system-packages -r /tmp/requirements.txt 2>/dev/null || true \
    && chmod +x /usr/local/bin/forwarder.py /usr/local/bin/forwarder-wrapper.sh \
    && chown forwarder:forwarder /usr/local/bin/forwarder.py /usr/local/bin/forwarder-wrapper.sh

# Copiar scripts
COPY scripts/entrypoint.sh /entrypoint.sh
COPY scripts/healthcheck.sh /usr/local/bin/healthcheck.sh
RUN chmod +x /entrypoint.sh /usr/local/bin/healthcheck.sh

# Copiar configuración de supervisord (sobrescribe el config por defecto)
COPY supervisord.conf /etc/supervisor/supervisord.conf

# Directorios de trabajo de Postfix + inicialización correcta de colas
RUN mkdir -p /var/spool/postfix/private /var/spool/postfix/maildrop \
    && chown -R postfix:postfix /var/spool/postfix \
    && newaliases \
    && postfix set-permissions 2>/dev/null || true

# Directorio de logs
RUN mkdir -p /var/log/supervisor

# Puerto SMTP
EXPOSE 25

# Healthcheck
HEALTHCHECK --interval=30s --timeout=10s --start-period=60s --retries=3 \
    CMD /usr/local/bin/healthcheck.sh

ENTRYPOINT ["/entrypoint.sh"]
