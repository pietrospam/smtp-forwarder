# smtp-forwarder

Gateway SMTP contenedorizado que recibe correos, filtra remitentes no autorizados y spam (SpamAssassin), y reenvía correos válidos a una API interna via HTTP POST.

## Requisitos

**Máquina local:**
- `bash`
- `ssh`
- `rsync` (o `scp`)

**Servidor remoto:**
- Linux x86_64
- Docker ≥ 24.0
- Docker Compose plugin v2 (o `docker-compose` v1)

## Inicio rápido

```bash
# 1. Clonar el repositorio
git clone https://github.com/tu-usuario/smtp-forwarder.git
cd smtp-forwarder

# 2. Configurar variables
cp .env.example .env
$EDITOR .env   # Editar SSH_HOST, ALLOWED_SENDER, API_URL, etc.

# 3. Desplegar
chmod +x deploy.sh
./deploy.sh
```

## Comandos disponibles

```bash
./deploy.sh              # Despliegue inicial completo (build + up)
./deploy.sh update       # Actualizar: sync archivos + rebuild + recrear contenedor
./deploy.sh rollback     # Rollback: recrea contenedor sin rebuild (usa imagen en cache)
./deploy.sh status       # Estado del contenedor
./deploy.sh logs         # Logs en tiempo real (últimas 100 líneas + follow)
./deploy.sh restart      # Reiniciar el contenedor
./deploy.sh stop         # Detener el contenedor
./deploy.sh destroy      # Detener, eliminar contenedor e imagen
```

## Variables de configuración

Ver [.env.example](.env.example) para la lista completa de variables.

| Variable | Descripción | Requerida |
|---|---|---|
| `SSH_HOST` | IP o hostname del servidor remoto | ✅ |
| `SSH_USER` | Usuario SSH | ✅ |
| `SSH_PORT` | Puerto SSH (default: 22) | ✅ |
| `SSH_KEY` | Ruta a la clave privada SSH | ❌ |
| `REMOTE_DIR` | Directorio de despliegue en el servidor | ✅ |
| `SMTP_DOMAIN` | Dominio SMTP aceptado | ✅ |
| `SMTP_PORT` | Puerto SMTP a exponer (default: 25) | ✅ |
| `ALLOWED_SENDER` | Email del remitente permitido | ✅ |
| `API_URL` | URL del endpoint de la API interna | ✅ |
| `API_TOKEN` | Bearer token para la API (opcional) | ❌ |
| `API_TIMEOUT` | Timeout HTTP en segundos (default: 10) | ✅ |
| `API_RETRY_COUNT` | Número de reintentos (default: 3) | ✅ |
| `API_RETRY_DELAY` | Segundos entre reintentos (default: 5) | ✅ |
| `SPAM_THRESHOLD` | Score SpamAssassin para rechazo (default: 5.0) | ✅ |
| `SPAM_REJECT` | `true`=rechaza spam, `false`=solo header (default: false) | ✅ |
| `LOG_LEVEL` | Nivel de log del forwarder (default: INFO) | ✅ |
| `CONTAINER_NAME` | Nombre del contenedor Docker | ✅ |

## Mailpit — Cliente web de correo

[Mailpit](https://github.com/axllent/mailpit) se despliega junto con smtp-forwarder en el servidor. Accedé a la UI desde el navegador para componer correos y ver el resultado del pipeline completo.

**Acceso a la web UI:**

```bash
# Opción A — Directo (puerto 8025 abierto en el firewall)
http://<SERVER_IP>:8025

# Opción B — Túnel SSH (recomendado si el puerto no está público)
ssh -L 8025:localhost:8025 $SSH_USER@$SSH_HOST
# Luego abrir: http://localhost:8025
```

**Flujo:** Correo compuesto en Mailpit → relay SMTP interno → Postfix → SpamAssassin → forwarder.py → API.

```bash
# Ver logs de Mailpit en el servidor
./deploy.sh logs
```

| Variable | Default | Descripción |
|---|---|---|
| `MAILPIT_WEB_PORT` | `8025` | Puerto del panel web en el servidor |
| `MAILPIT_SMTP_PORT` | `1025` | Puerto SMTP externo de Mailpit |

---

## Prueba rápida post-despliegue

```bash
# Verificar puerto SMTP
nc -zv $SSH_HOST $SMTP_PORT

# Enviar correo válido (requiere swaks)
swaks \
  --to inbox@$SMTP_DOMAIN \
  --from pietrosoft@gmail.com \
  --server $SSH_HOST:$SMTP_PORT \
  --header "Subject: Test" \
  --body "Correo de prueba."

# Correo desde remitente no permitido (debe ser rechazado con 550)
swaks \
  --to inbox@$SMTP_DOMAIN \
  --from adversario@evil.com \
  --server $SSH_HOST:$SMTP_PORT

# Prueba de spam GTUBE (debe añadir X-Spam-Flag: YES)
swaks \
  --to inbox@$SMTP_DOMAIN \
  --from pietrosoft@gmail.com \
  --server $SSH_HOST:$SMTP_PORT \
  --body "XJS*C4JDBQADN1.NSBN3*2IDNEN*GTUBE-STANDARD-ANTI-UBE-TEST-EMAIL*C.34X"
```

## Payload JSON enviado a la API

El forwarder envía un `POST` a `API_URL` con el siguiente JSON:

```json
{
  "envelope": { "sender": "...", "recipient": "..." },
  "headers": {
    "from": "...", "to": "...", "cc": null,
    "subject": "...", "date": "...",
    "message_id": "...", "reply_to": null
  },
  "meta": {
    "client_ip": "...", "spam_score": 1.2,
    "spam_flag": false, "spam_status": "...",
    "received_at": "2026-03-14T10:30:05Z"
  },
  "body": {
    "text_plain": "...", "text_html": null,
    "raw_base64": "..."
  },
  "attachments": []
}
```

## Estructura del repositorio

```
smtp-forwarder/
├── SPEC.md
├── README.md
├── .env.example
├── .gitignore
├── deploy.sh
├── docker/
│   ├── Dockerfile
│   ├── compose.yaml
│   ├── supervisord.conf
│   ├── postfix/
│   │   ├── main.cf.tpl
│   │   ├── master.cf.tpl
│   │   └── sender_access.tpl
│   ├── spamassassin/
│   │   └── local.cf
│   ├── forwarder/
│   │   ├── forwarder.py
│   │   └── requirements.txt
│   └── scripts/
│       ├── entrypoint.sh
│       └── healthcheck.sh
└── docs/
    └── architecture.md
```

## Advertencia de seguridad

La validación del remitente en este MVP se basa en el envelope sender (MAIL FROM) y el header `From:`. **Estas validaciones pueden ser falsificadas.** Son adecuadas para entornos controlados. Ver `SPEC.md` sección 18 para mejoras futuras (SPF, DKIM, DMARC).
