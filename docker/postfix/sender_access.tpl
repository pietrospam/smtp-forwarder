# Mapa de acceso por remitente para Postfix
# Generado desde sender_access.tpl via envsubst en entrypoint.sh
#
# Formato: <patron>   <accion>
#
# SEGURIDAD: El envelope sender (MAIL FROM) puede ser falsificado por cualquier
# cliente SMTP. Esta restricción es necesaria pero no suficiente para garantizar
# autenticidad. Ver SPEC.md sección 13.5 y sección 18 para mejoras futuras.
#
# Solo se permite el/los remitente(s) configurado(s) en ALLOWED_SENDER.
# El archivo final se genera dinámicamente desde entrypoint.sh.
# (No editar directamente; use la variable ALLOWED_SENDER en el .env)
