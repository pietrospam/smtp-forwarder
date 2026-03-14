# ─── Compatibilidad ─────────────────────────────────────────────────────
compatibility_level = 3.6

# ─── Identidad del servidor ─────────────────────────────────────────────────
myhostname = ${SMTP_DOMAIN}
mydomain   = ${SMTP_DOMAIN}
myorigin   = ${SMTP_DOMAIN}

# ─── Destinos locales ────────────────────────────────────────────────────────
mydestination = ${SMTP_DOMAIN}, localhost.localdomain, localhost
mynetworks    = 127.0.0.0/8

# Aceptar cualquier destinatario del dominio (el forwarder maneja la entrega)
local_recipient_maps =

# ─── Interfaces de escucha ───────────────────────────────────────────────────
inet_interfaces = all
inet_protocols  = all

# ─── Restricciones SMTP (anti-relay) ────────────────────────────────────────
smtpd_relay_restrictions =
    permit_mynetworks,
    reject_unauth_destination

# ─── Filtrado por remitente ──────────────────────────────────────────────────
# Verifica el envelope sender (MAIL FROM) contra el mapa de acceso.
# SEGURIDAD: Este valor puede ser falsificado; ver SPEC.md sección 13.5
smtpd_sender_restrictions =
    check_sender_access hash:/etc/postfix/sender_access,
    reject

# ─── Entrega final al forwarder ──────────────────────────────────────────────
# El correo (de remitente permitido) se entrega al forwarder Python via pipe.
# forwarder.py es responsable de pasar el mail por spamc (SpamAssassin) antes
# de construir el payload JSON y realizar el HTTP POST.
# Este diseño evita la complejidad del re-inject loop de content_filter.
mailbox_transport = forwarder

# ─── Parámetros generales de seguridad ──────────────────────────────────────
# No divulgar versión de Postfix
smtpd_banner = ${SMTP_DOMAIN} ESMTP
disable_vrfy_command = yes
smtpd_helo_required  = yes

# ─── Logging directo a stdout (visible en docker logs) ─────────────────────
# Disponible desde Postfix 3.4; elimina dependencia de syslog
maillog_file = /dev/stdout

# ─── Cola y tiempos ──────────────────────────────────────────────────────────
# Tiempo máximo en cola: 1 día (evita acumulación indefinida)
maximal_queue_lifetime  = 1d
bounce_queue_lifetime   = 1d
maximal_backoff_time    = 4000s
minimal_backoff_time    = 300s

# ─── Límites de tamaño ───────────────────────────────────────────────────────
# Máximo 25 MB por mensaje
message_size_limit = 26214400

# ─── Logs ────────────────────────────────────────────────────────────────────
# maillog_file = /dev/stdout está configurado más arriba (sección seguridad)
