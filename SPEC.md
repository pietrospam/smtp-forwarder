# SPEC: smtp-forwarder

> **Estado:** Draft v1.0  
> **Fecha:** 2026-03-14  
> **Autor:** (arquitecto responsable)  
> **Revisión:** pendiente  

---

## Tabla de contenidos

1. [Resumen ejecutivo](#1-resumen-ejecutivo)
2. [Objetivo](#2-objetivo)
3. [Alcance](#3-alcance)
4. [Fuera de alcance](#4-fuera-de-alcance)
5. [Supuestos y decisiones de diseño](#5-supuestos-y-decisiones-de-diseño)
6. [Arquitectura propuesta](#6-arquitectura-propuesta)
7. [Estructura del repositorio](#7-estructura-del-repositorio)
8. [Variables de configuración](#8-variables-de-configuración)
9. [Flujo operativo paso a paso](#9-flujo-operativo-paso-a-paso)
10. [Requisitos funcionales](#10-requisitos-funcionales)
11. [Requisitos no funcionales](#11-requisitos-no-funcionales)
12. [Detalle del proceso de despliegue remoto](#12-detalle-del-proceso-de-despliegue-remoto)
13. [Detalle del filtrado SMTP](#13-detalle-del-filtrado-smtp)
14. [Detalle del envío HTTP POST a la API interna](#14-detalle-del-envío-http-post-a-la-api-interna)
15. [Estrategia de logs y observabilidad](#15-estrategia-de-logs-y-observabilidad)
16. [Estrategia de errores y recuperación](#16-estrategia-de-errores-y-recuperación)
17. [Riesgos y mitigaciones](#17-riesgos-y-mitigaciones)
18. [Mejoras futuras](#18-mejoras-futuras)
19. [Criterios de aceptación](#19-criterios-de-aceptación)
20. [Plan de pruebas](#20-plan-de-pruebas)
21. [Checklist de implementación](#21-checklist-de-implementación)
22. [Entorno de pruebas local (Mailpit)](#22-entorno-de-pruebas-local-mailpit)

---

## 1. Resumen ejecutivo

**smtp-forwarder** es un sistema autocontenido desplegable via Docker en cualquier servidor Linux remoto con Docker instalado. Su función principal es actuar como gateway SMTP de entrada: recibe correos electrónicos, aplica un pipeline de filtrado (remitente permitido + análisis antispam via SpamAssassin), y reenvía el contenido de correos válidos a una API interna mediante HTTP POST con payload JSON estructurado.

El despliegue completo se automatiza a través de un único script de shell configurable que conecta al servidor remoto por SSH, sube los artefactos necesarios, construye la imagen Docker y levanta el servicio. El sistema está diseñado para ser simple, reproducible, observable y seguro para un contexto de MVP.

---

## 2. Objetivo

Proveer una solución **automatizada, contenedorizada y configurable** que:

- Reciba correos SMTP en un servidor remoto.
- Filtre remitentes no autorizados y correo spam.
- Reenvíe correos válidos a una API interna vía HTTP POST con payload JSON.
- Se despliegue con un único comando desde una máquina local con acceso SSH al servidor.

---

## 3. Alcance

| Componente | Incluido |
|---|---|
| Script de despliegue remoto automatizado | ✅ |
| Imagen Docker con Postfix + SpamAssassin + forwarder | ✅ |
| Filtrado por remitente permitido (envelope + header From) | ✅ |
| Análisis antispam con SpamAssassin | ✅ |
| Envío HTTP POST a API interna con payload JSON | ✅ |
| Configuración completa por variables de entorno | ✅ |
| Rechazo/descarte de correos no autorizados | ✅ |
| Logs estructurados y observables | ✅ |
| Soporte de actualización idempotente | ✅ |
| Soporte de rollback básico | ✅ |
| Archivo `.env.example` | ✅ |
| Documentación de mejoras futuras de seguridad | ✅ |
| Cliente web de correo (**Mailpit**) en el servidor | ✅ |

---

## 4. Fuera de alcance

- Envío de correos salientes (solo recepción y forwarding interno).
- Interfaz web de **administración avanzada o dashboard de producción** (más allá de Mailpit).
- Almacenamiento persistente de correos recibidos (no es un buzón).
- Validación SPF/DKIM/DMARC (documentado como mejora futura).
- Cifrado TLS/STARTTLS en la recepción SMTP (mejora futura).
- Alta disponibilidad o balanceo de carga.
- Gestión de certificados TLS automáticos (Let's Encrypt, etc.).
- Autenticación de usuarios SMTP (el servidor solo acepta correos, no envía).
- Integración con bases de datos externas.
- Sistema de colas persistentes para la API (más allá de reintentos básicos).

---

## 5. Supuestos y decisiones de diseño

### 5.1 Supuestos

- El servidor remoto **ya tiene Docker y Docker Compose instalados** y el usuario SSH tiene permisos para ejecutarlos.
- La máquina local desde donde se ejecuta el script tiene `ssh`, `scp` o `rsync` disponibles.
- El puerto SMTP (25 por defecto) está accesible en el servidor remoto o se puede configurar un puerto alternativo.
- La API interna es accesible desde dentro del contenedor Docker (misma red, IP interna o nombre de servicio).
- El sistema operativo del servidor remoto es Linux con systemd o similar (no se requiere para el MVP).
- El servidor no actúa como relay abierto; solo acepta correos hacia el dominio configurado.

### 5.2 Decisiones de diseño

#### Stack SMTP: Postfix + SpamAssassin + script Python/shell

**Decisión:** Usar Postfix como MTA, SpamAssassin como motor antispam, y un script Python como content filter que realiza el HTTP POST.

**Justificación:**
- Postfix es el MTA de referencia en Linux: maduro, ampliamente documentado, soporte nativo de `content_filter` y `sender_access` maps.
- SpamAssassin es la solución antispam de referencia open-source con integración nativa en Postfix via `spamc`/`spamassassin`.
- Un content filter en Python permite lógica arbitraria (parsing MIME, construcción del payload JSON, HTTP POST con reintentos) con librerías estándar.
- Alternativas descartadas:
  - **Haraka (Node.js):** Overhead de runtime Node, menor madurez operativa.
  - **Mailpit/MailHog:** Herramientas de desarrollo, no aptas para filtrado en producción.
  - **Amavis:** Mayor complejidad de configuración que el beneficio que aporta en MVP.
  - **Postfix solo con `pipe`:** Menos control sobre el flujo de error y retry.

#### Imagen base: `debian:bookworm-slim`

**Justificación:** Postfix y SpamAssassin tienen paquetes Debian bien mantenidos. `slim` reduce la superficie de ataque. Alpine no es ideal para Postfix por compatibilidad con `musl libc`.

#### Un solo contenedor para MVP

**Decisión:** Postfix, SpamAssassin (`spamd`) y el forwarder Python corren en el mismo contenedor.

**Justificación:** Simplifica el despliegue para MVP. La separación en múltiples contenedores (Postfix | SpamAssassin | forwarder) es una mejora futura viable con Docker Compose networks.

#### Rechazo vs. descarte de correos no autorizados

**Decisión:** Los correos de remitentes no permitidos son **rechazados** (SMTP 550) durante la fase SMTP, no silenciados.

**Justificación:** El rechazo activo notifica al remitente legítimo si hubo un error de configuración. El silenciado (blackhole) es más opaco. Para el MVP, el rechazo explícito es más seguro operativamente.

---

## 6. Arquitectura propuesta

```
┌─────────────────────────────────────────────────────────────────┐
│  Servidor remoto Linux (configurable via SSH)                   │
│                                                                 │
│  ┌──────────────────────────────────────────────────────────┐   │
│  │  Docker Container: smtp-forwarder                        │   │
│  │                                                          │   │
│  │  ┌─────────────┐    ┌──────────────┐    ┌────────────┐  │   │
│  │  │   Postfix   │───▶│ SpamAssassin │───▶│  Forwarder │  │   │
│  │  │  (port 25)  │    │   (spamd)    │    │  (Python)  │  │   │
│  │  └─────────────┘    └──────────────┘    └────────────┘  │   │
│  │         │                                      │         │   │
│  │   [sender_access]                        HTTP POST       │   │
│  │   [filtro remit.]                              │         │   │
│  └──────────────────────────────────────────────────────────┘   │
│                                                    │             │
└────────────────────────────────────────────────────┼─────────────┘
                                                     ▼
                                           API interna (configurable)
                                           POST /endpoint
                                           Bearer Token (opcional)
```

### Flujo de datos de un correo entrante

```
[Remitente externo]
       │
       ▼ SMTP conexión entrante
[Postfix: check_sender_access]
       │
       ├─ Remitente NO permitido ──▶ RECHAZO 550 (fin)
       │
       ▼ Remitente permitido
[Postfix: content_filter → spamc]
       │
       ▼
[SpamAssassin: scoring]
       │
       ├─ Score > umbral ──▶ Header X-Spam-Flag: YES (descarte configurable)
       │
       ▼ Mail aceptado
[Postfix: pipe → forwarder.py]
       │
       ▼
[forwarder.py: parse MIME + construir JSON + HTTP POST]
       │
       ├─ API responde 2xx ──▶ Exit 0 (Postfix: entrega OK)
       ├─ API responde 5xx ──▶ Exit 69 (Postfix: tempfail, reintento)
       └─ Timeout/error   ──▶ Exit 69 (Postfix: tempfail, reintento)
```

---

## 7. Estructura del repositorio

```
smtp-forwarder/
├── SPEC.md                          # Este documento
├── README.md                        # Instrucciones de uso rápido
├── .env.example                     # Variables de entorno de ejemplo
├── .gitignore                       # Ignorar .env y archivos sensibles
│
├── deploy.sh                        # Script principal de despliegue remoto
│
├── docker/
│   ├── Dockerfile                   # Imagen del contenedor
│   ├── compose.yaml                 # Docker Compose (o docker-compose.yml)
│   │
│   ├── postfix/
│   │   ├── main.cf.tpl              # Plantilla de configuración principal de Postfix
│   │   ├── master.cf.tpl            # Plantilla de master.cf de Postfix
│   │   └── sender_access.tpl       # Plantilla del mapa de acceso por remitente
│   │
│   ├── spamassassin/
│   │   ├── local.cf                 # Reglas locales de SpamAssassin
│   │   └── v310.pre                 # Configuración de plugins (opcional)
│   │
│   ├── forwarder/
│   │   ├── forwarder.py             # Script Python: parsing + HTTP POST
│   │   └── requirements.txt         # Dependencias Python (solo stdlib esperada)
│   │
│   └── scripts/
│       ├── entrypoint.sh            # Entrypoint del contenedor
│       └── healthcheck.sh           # Script de healthcheck
│
└── docs/
    └── architecture.md              # Diagrama de arquitectura detallado (opcional)
```

---

## 8. Variables de configuración

### 8.1 Variables del script de despliegue (`deploy.sh`)

Estas variables controlan la conexión SSH y el comportamiento del script. Pueden definirse como variables de entorno o en un archivo `.env` local (no subido al repositorio).

| Variable | Descripción | Valor por defecto | Requerida |
|---|---|---|---|
| `SSH_HOST` | IP o hostname del servidor remoto | — | ✅ |
| `SSH_USER` | Usuario SSH del servidor remoto | `root` | ✅ |
| `SSH_PORT` | Puerto SSH | `22` | ✅ |
| `SSH_KEY` | Ruta a la clave privada SSH (opcional) | `~/.ssh/id_rsa` | ❌ |
| `REMOTE_DIR` | Directorio de despliegue en el servidor remoto | `/opt/smtp-forwarder` | ✅ |

### 8.2 Variables de la aplicación (`.env` en servidor remoto)

Estas variables se inyectan al contenedor y controlan el comportamiento del servicio SMTP y el forwarder.

| Variable | Descripción | Valor de ejemplo | Requerida |
|---|---|---|---|
| `SMTP_DOMAIN` | Dominio SMTP aceptado por Postfix | `mail.example.com` | ✅ |
| `SMTP_PORT` | Puerto SMTP a exponer | `25` | ✅ |
| `ALLOWED_SENDER` | Dirección de email del remitente permitido | `pietrosoft@gmail.com` | ✅ |
| `API_URL` | URL completa del endpoint de la API interna | `http://192.168.1.10:8080/api/mail` | ✅ |
| `API_TOKEN` | Bearer token para autenticación en la API | `supersecrettoken123` | ❌ |
| `API_TIMEOUT` | Timeout en segundos para el HTTP POST | `10` | ✅ |
| `API_RETRY_COUNT` | Número de reintentos ante fallo de API | `3` | ✅ |
| `API_RETRY_DELAY` | Segundos entre reintentos | `5` | ✅ |
| `SPAM_THRESHOLD` | Score de SpamAssassin a partir del cual se descarta | `5.0` | ✅ |
| `SPAM_REJECT` | `true` = rechaza spam; `false` = solo añade header | `false` | ✅ |
| `LOG_LEVEL` | Nivel de log del forwarder (`DEBUG`, `INFO`, `WARNING`, `ERROR`) | `INFO` | ✅ |
| `CONTAINER_NAME` | Nombre del contenedor Docker | `smtp-forwarder` | ✅ |

### 8.3 Archivo `.env.example`

```dotenv
# ─── Configuración SSH (para deploy.sh) ──────────────────────────
SSH_HOST=192.168.100.113
SSH_USER=root
SSH_PORT=22
SSH_KEY=~/.ssh/id_rsa
REMOTE_DIR=/opt/smtp-forwarder

# ─── Configuración SMTP ──────────────────────────────────────────
SMTP_DOMAIN=mail.example.com
SMTP_PORT=25
ALLOWED_SENDER=pietrosoft@gmail.com

# ─── Configuración API interna ───────────────────────────────────
API_URL=http://192.168.1.10:8080/api/mail
API_TOKEN=
API_TIMEOUT=10
API_RETRY_COUNT=3
API_RETRY_DELAY=5

# ─── Configuración SpamAssassin ──────────────────────────────────
SPAM_THRESHOLD=5.0
SPAM_REJECT=false

# ─── Configuración general ───────────────────────────────────────
LOG_LEVEL=INFO
CONTAINER_NAME=smtp-forwarder
```

---

## 9. Flujo operativo paso a paso

### 9.1 Despliegue inicial

```
Operador
   │
   ├─ 1. Clona el repositorio localmente
   ├─ 2. Copia .env.example → .env y edita valores
   ├─ 3. Ejecuta: ./deploy.sh
   │         │
   │         ├─ Valida prerequisitos locales (ssh, rsync/scp)
   │         ├─ Valida conectividad SSH al servidor
   │         ├─ Valida Docker y Docker Compose en servidor remoto
   │         ├─ Crea REMOTE_DIR en servidor remoto si no existe
   │         ├─ Copia archivos del proyecto al servidor remoto
   │         ├─ Genera .env en servidor remoto desde variables locales
   │         ├─ Genera archivos de configuración desde plantillas (.tpl)
   │         ├─ Ejecuta: docker compose build
   │         ├─ Ejecuta: docker compose up -d
   │         └─ Verifica que el contenedor esté "healthy"
   │
   └─ 4. Verifica: ./deploy.sh status
```

### 9.2 Actualización

```bash
# Editar variables en .env si es necesario, luego:
./deploy.sh update
# El script sube archivos actualizados, reconstruye imagen y hace:
# docker compose up -d --build --force-recreate
```

### 9.3 Rollback básico

```bash
./deploy.sh rollback
# El script ejecuta en el servidor remoto:
# docker compose down && docker compose up -d --no-build
# (usando la imagen anterior si existe en cache)
```

### 9.4 Comandos de operación

```bash
./deploy.sh status    # Muestra estado del contenedor
./deploy.sh logs      # Muestra últimas 100 líneas de log y sigue
./deploy.sh restart   # Reinicia el contenedor
./deploy.sh stop      # Detiene el contenedor
./deploy.sh destroy   # Detiene y elimina contenedor e imagen
```

---

## 10. Requisitos funcionales

### RF-01 — Recepción SMTP

- El sistema DEBE escuchar conexiones SMTP en el puerto configurado (`SMTP_PORT`).
- El sistema DEBE aceptar correos dirigidos al dominio `SMTP_DOMAIN`.
- El sistema NO DEBE funcionar como relay abierto (solo acepta correos hacia `SMTP_DOMAIN`).
- El sistema DEBE responder correctamente a comandos EHLO/HELO, MAIL FROM, RCPT TO, DATA.

### RF-02 — Filtrado por remitente

- El sistema DEBE verificar el **envelope sender** (MAIL FROM) contra `ALLOWED_SENDER`.
- El sistema DEBE también verificar el **header `From:`** como capa adicional.
- Si el envelope sender no coincide con `ALLOWED_SENDER`, el sistema DEBE responder con código SMTP **550** y mensaje descriptivo.
- El sistema NO DEBE entregar ni procesar correos de remitentes no autorizados.
- La comparación de remitentes DEBE ser **case-insensitive**.

### RF-03 — Filtrado antispam (SpamAssassin)

- El sistema DEBE analizar el contenido de todos los correos de remitentes permitidos con SpamAssassin.
- SpamAssassin DEBE añadir cabeceras `X-Spam-Status` y `X-Spam-Score` al correo.
- Si el score supera `SPAM_THRESHOLD`:
  - Si `SPAM_REJECT=true`: el correo ES RECHAZADO con código 550.
  - Si `SPAM_REJECT=false`: el correo ES ENTREGADO al forwarder con la cabecera `X-Spam-Flag: YES`.
- El score de spam DEBE incluirse en el payload JSON enviado a la API.

### RF-04 — Reenvío HTTP POST

- El sistema DEBE parsear el correo en formato MIME.
- El sistema DEBE construir un payload JSON (ver sección 14) y enviarlo a `API_URL`.
- El request DEBE incluir el header `Content-Type: application/json`.
- Si `API_TOKEN` está definido, el request DEBE incluir `Authorization: Bearer <API_TOKEN>`.
- El sistema DEBE respetar el timeout configurado en `API_TIMEOUT`.
- El sistema DEBE implementar reintentos (ver sección 16).

### RF-05 — Despliegue automatizado

- El script `deploy.sh` DEBE funcionar con una única ejecución (`./deploy.sh`).
- El script DEBE ser idempotente: ejecutarlo varias veces no debe causar errores ni duplicaciones.
- El script DEBE validar prerequisitos antes de intentar el despliegue.
- El script DEBE fallar con mensajes claros y código de salida no-cero si algo falla.

### RF-06 — Configuración por variables de entorno

- Toda configuración operativa DEBE ser configurable mediante variables de entorno.
- No DEBE existir ningún valor sensible (tokens, IPs, dominios) hardcodeado en el código fuente.
- Las plantillas `.tpl` DEBEN sustituir variables de entorno en tiempo de arranque del contenedor.

### RF-07 — Logs

- Postfix DEBE escribir logs a stdout/stderr (capturables por Docker).
- El forwarder Python DEBE escribir logs en formato estructurado (timestamp, nivel, mensaje).
- Los eventos mínimos a loguear son:
  - Correo recibido (remitente, destinatario, message-id)
  - Resultado del filtro de remitente
  - Score de SpamAssassin
  - Resultado del HTTP POST (código de respuesta o error)
  - Reintentos realizados

---

## 11. Requisitos no funcionales

| ID | Requisito | Métrica / Criterio |
|---|---|---|
| RNF-01 | **Simplicidad** | El despliegue completo NO requiere más de 3 comandos. |
| RNF-02 | **Bajo consumo de recursos** | El contenedor en idle NO supera 128 MB de RAM. |
| RNF-03 | **Facilidad de mantenimiento** | Toda la configuración centralizada en `.env`. No editar archivos internos del contenedor. |
| RNF-04 | **Idempotencia** | `./deploy.sh` ejecutado N veces produce el mismo estado final. |
| RNF-05 | **Observabilidad** | Los logs son accesibles con `./deploy.sh logs` sin conectarse al servidor. |
| RNF-06 | **Seguridad MVP** | No relay abierto. Filtro de remitente activo. Token API opcional. Sin credenciales en código fuente. |
| RNF-07 | **Portabilidad** | El sistema DEBE funcionar en cualquier servidor Linux x86_64 con Docker ≥ 24.0 y Compose ≥ 2.0. |
| RNF-08 | **Tiempo de despliegue** | El despliegue inicial (build incluido) DEBE completarse en menos de 10 minutos con conexión estándar. |
| RNF-09 | **Evolución futura** | La arquitectura DEBE permitir añadir SPF/DKIM/DMARC y múltiples remitentes sin reescritura. |

---

## 12. Detalle del proceso de despliegue remoto

### 12.1 Prerequisitos validados por `deploy.sh`

El script DEBE verificar, en orden, los siguientes prerequisitos y abortar con mensaje descriptivo si alguno falla:

**Locales:**
1. `ssh` disponible en PATH.
2. `rsync` o `scp` disponible en PATH.
3. Archivo `.env` existe en el directorio local.
4. Variables requeridas (`SSH_HOST`, `SSH_USER`, `API_URL`, `ALLOWED_SENDER`, `SMTP_DOMAIN`) definidas en `.env`.

**Remotos (via SSH):**
5. Conectividad SSH al servidor (`ssh -o ConnectTimeout=5`).
6. `docker` disponible en PATH del usuario remoto.
7. `docker compose` disponible (plugin v2) o `docker-compose` (v1 como fallback).
8. El usuario remoto tiene permisos para ejecutar Docker (grupo `docker` o root).

### 12.2 Pasos de despliegue

```
1. Cargar variables desde .env local
2. Validar prerequisitos (locales + remotos)
3. ssh: mkdir -p $REMOTE_DIR
4. rsync/scp: subir directorio docker/ completo a $REMOTE_DIR/
5. scp: subir .env a $REMOTE_DIR/.env
6. ssh: cd $REMOTE_DIR && docker compose build --no-cache   [solo en deploy inicial o --build flag]
7. ssh: cd $REMOTE_DIR && docker compose up -d
8. ssh: sleep 5 && docker inspect --format='{{.State.Health.Status}}' $CONTAINER_NAME
9. Si health != "healthy" en 60s: mostrar logs y fallar con exit 1
10. Mostrar mensaje de éxito con IP:puerto del servicio SMTP
```

### 12.3 Modo de actualización (`deploy.sh update`)

```
1. Cargar variables desde .env local
2. Validar prerequisitos
3. rsync: sincronizar solo archivos modificados
4. ssh: cd $REMOTE_DIR && docker compose up -d --build --force-recreate
5. Verificar health (igual que en despliegue inicial)
```

### 12.4 Rollback (`deploy.sh rollback`)

**Estrategia:** El rollback en MVP se basa en que Docker mantiene layers de imagen en cache. El script:

```
1. ssh: cd $REMOTE_DIR && docker compose down
2. ssh: docker compose up -d --no-build
```

> **Limitación documentada:** Este rollback solo funciona si la imagen anterior existe en cache local del servidor. Si la imagen fue eliminada (por `docker system prune`), el rollback no es posible sin un registry. La mejora futura es publicar imágenes versionadas en un registry (Docker Hub, GHCR, etc.).

### 12.5 Generación de configuración desde plantillas

Durante `entrypoint.sh`, el contenedor DEBE:

1. Leer variables de entorno.
2. Sustituir variables en archivos `.tpl` usando `envsubst`.
3. Escribir los archivos de configuración resultantes en sus rutas finales:
   - `main.cf.tpl` → `/etc/postfix/main.cf`
   - `master.cf.tpl` → `/etc/postfix/master.cf`
   - `sender_access.tpl` → `/etc/postfix/sender_access`
4. Ejecutar `postmap /etc/postfix/sender_access` para generar el mapa `.db`.
5. Iniciar `spamd` en modo daemon.
6. Iniciar Postfix.

---

## 13. Detalle del filtrado SMTP

### 13.1 Filtrado por remitente (Postfix `sender_access`)

Postfix DEBE configurarse con la directiva `smtpd_sender_restrictions` usando un mapa `sender_access`:

```
# sender_access (generado desde sender_access.tpl)
pietrosoft@gmail.com   OK
@gmail.com             REJECT Solo se permite el remitente autorizado
```

> **Nota de seguridad:**
> El mapa `sender_access` verifica el **envelope sender** (MAIL FROM del protocolo SMTP). Este valor es **configurable por el cliente SMTP** y puede ser falsificado. Esta validación es **necesaria pero no suficiente** para garantizar autenticidad del remitente.

La configuración de Postfix DEBE incluir:

```
smtpd_sender_restrictions =
    check_sender_access hash:/etc/postfix/sender_access,
    reject
```

### 13.2 Integración con SpamAssassin

Postfix DEBE estar configurado para pasar el correo a SpamAssassin como `content_filter`:

```
# En main.cf
content_filter = spamassassin
```

```
# En master.cf
spamassassin unix  -  n  n  -  -  pipe
    flags=R user=spamd argv=/usr/bin/spamc -f -e /usr/sbin/sendmail -oi -f ${sender} ${recipient}
```

SpamAssassin DEBE configurarse con:

```
# local.cf
required_score          ${SPAM_THRESHOLD}
report_safe             0
rewrite_header Subject  [SPAM]
add_header all Status   _YESNO_, score=_SCORE_ required=_REQD_
```

### 13.3 Configuración Postfix completa requerida (`main.cf`)

La plantilla DEBE definir al menos:

| Directiva | Valor |
|---|---|
| `myhostname` | `${SMTP_DOMAIN}` |
| `mydestination` | `${SMTP_DOMAIN}, localhost` |
| `mynetworks` | `127.0.0.0/8` (solo localhost; no relay) |
| `inet_interfaces` | `all` |
| `smtpd_relay_restrictions` | `permit_mynetworks, reject` |
| `smtpd_sender_restrictions` | `check_sender_access hash:/etc/postfix/sender_access, reject` |
| `smtpd_recipient_restrictions` | `permit_mynetworks, reject_unauth_destination` |
| `mailbox_transport` | `lmtp:unix:/var/spool/postfix/private/forwarder` |
| `content_filter` | `spamassassin` |

### 13.4 Entrega final al forwarder

Postfix DEBE entregar el correo filtrado al script `forwarder.py` mediante el mecanismo `pipe` de Postfix. La configuración en `master.cf`:

```
forwarder unix  -  n  n  -  -  pipe
    flags=Rq user=forwarder argv=/usr/local/bin/forwarder.py
    --sender=${sender}
    --recipient=${recipient}
```

El script `forwarder.py` DEBE recibir el correo completo por **stdin**.

### 13.5 Advertencia de seguridad del filtrado (MVP)

> ⚠️ **IMPORTANTE — Documentado explícitamente:**
>
> La validación de remitente implementada en este MVP se basa en:
> - Verificación del **envelope sender** (MAIL FROM) via `sender_access` de Postfix.
> - Verificación del **header `From:`** en `forwarder.py`.
>
> **Estas validaciones NO son criptográficamente fuertes.** Cualquier cliente SMTP puede configurar un `MAIL FROM` con la dirección permitida. La verificación del header `From:` es igualmente trivial de falsificar.
>
> Esta estrategia es **aceptable para MVP** en entornos controlados (red interna, servidor no expuesto a internet público con spam activo).
>
> Ver sección 18 (Mejoras futuras) para la estrategia de hardening de autenticación.

---

## 14. Detalle del envío HTTP POST a la API interna

### 14.1 Payload JSON

El forwarder DEBE enviar un HTTP POST con `Content-Type: application/json` y el siguiente payload:

```json
{
  "envelope": {
    "sender": "pietrosoft@gmail.com",
    "recipient": "inbox@mail.example.com"
  },
  "headers": {
    "from": "Pietro Soft <pietrosoft@gmail.com>",
    "to": "inbox@mail.example.com",
    "cc": null,
    "subject": "Asunto del correo",
    "date": "Sat, 14 Mar 2026 10:30:00 +0000",
    "message_id": "<unique-id@mail.example.com>",
    "reply_to": null
  },
  "meta": {
    "client_ip": "203.0.113.42",
    "spam_score": 1.2,
    "spam_flag": false,
    "spam_status": "No, score=1.2 required=5.0",
    "received_at": "2026-03-14T10:30:05Z"
  },
  "body": {
    "text_plain": "Contenido del correo en texto plano",
    "text_html": "<p>Contenido HTML si existe</p>",
    "raw_base64": "UmVjZWl2ZWQ6IGZyb20gW..."
  },
  "attachments": [
    {
      "filename": "documento.pdf",
      "content_type": "application/pdf",
      "size_bytes": 45231,
      "content_base64": "JVBERi0xLjQ..."
    }
  ]
}
```

**Descripción de campos:**

| Campo | Tipo | Descripción |
|---|---|---|
| `envelope.sender` | string | Envelope sender (MAIL FROM SMTP) |
| `envelope.recipient` | string | Envelope recipient (RCPT TO SMTP) |
| `headers.from` | string | Header `From:` del correo |
| `headers.to` | string | Header `To:` del correo |
| `headers.cc` | string\|null | Header `Cc:` o null si no existe |
| `headers.subject` | string | Header `Subject:` |
| `headers.date` | string | Header `Date:` original |
| `headers.message_id` | string | Header `Message-ID:` |
| `headers.reply_to` | string\|null | Header `Reply-To:` o null |
| `meta.client_ip` | string\|null | IP del cliente SMTP si disponible en headers `Received:` |
| `meta.spam_score` | float | Score numérico de SpamAssassin |
| `meta.spam_flag` | boolean | `true` si `X-Spam-Flag: YES` |
| `meta.spam_status` | string | Valor completo del header `X-Spam-Status` |
| `meta.received_at` | string (ISO8601) | Timestamp de recepción en UTC |
| `body.text_plain` | string\|null | Contenido de la parte `text/plain` |
| `body.text_html` | string\|null | Contenido de la parte `text/html` |
| `body.raw_base64` | string | Correo raw completo codificado en base64 |
| `attachments` | array | Lista de adjuntos (puede estar vacía) |
| `attachments[].filename` | string | Nombre del archivo adjunto |
| `attachments[].content_type` | string | MIME type del adjunto |
| `attachments[].size_bytes` | integer | Tamaño en bytes |
| `attachments[].content_base64` | string | Contenido del adjunto en base64 |

### 14.2 Headers HTTP del request

```
POST /api/mail HTTP/1.1
Host: <host de API_URL>
Content-Type: application/json
Authorization: Bearer <API_TOKEN>     ← solo si API_TOKEN está definido
X-Forwarder-Version: 1.0
X-Message-ID: <message-id del correo>
```

### 14.3 Manejo de respuestas de la API

| Código HTTP | Acción del forwarder | Exit code a Postfix |
|---|---|---|
| `2xx` (200, 201, 202) | Log de éxito, fin del procesamiento | `0` (entrega OK) |
| `4xx` (400, 401, 403) | Log de error permanente, NO reintentar | `69` (tempfail — para examen futuro) |
| `5xx` (500, 502, 503) | Log de error, reintentar según política | `69` (tempfail) |
| Timeout | Log de timeout, reintentar | `69` (tempfail) |
| Error de red | Log de error de conexión, reintentar | `69` (tempfail) |

> **Nota sobre exit code 69 y Postfix:** Cuando el forwarder retorna código `69` (EX_UNAVAILABLE), Postfix trata la entrega como `tempfail` y reintentará según su política de retry (`defer_transports`). Esto garantiza que un fallo transitorio de la API no cause pérdida de correos.

### 14.4 Política de reintentos en el forwarder

El forwarder DEBE implementar reintentos internos **antes** de retornar a Postfix:

```
Intento 1
   ├─ Éxito → exit 0
   └─ Fallo → esperar API_RETRY_DELAY segundos
Intento 2
   ├─ Éxito → exit 0
   └─ Fallo → esperar API_RETRY_DELAY segundos
...
Intento N (API_RETRY_COUNT)
   ├─ Éxito → exit 0
   └─ Fallo → log de error final → exit 69 (Postfix reintentará)
```

- `API_RETRY_COUNT` por defecto: `3`
- `API_RETRY_DELAY` por defecto: `5` segundos
- `API_TIMEOUT` por defecto: `10` segundos por request

### 14.5 Validación del envelope sender en `forwarder.py`

Antes de enviar el POST, el forwarder DEBE verificar que `--sender` (pasado como argumento desde Postfix) coincida con `ALLOWED_SENDER` (variable de entorno). Si no coincide:

- Log de warning con detalle completo.
- Descartar el correo (exit 0, no retornar error a Postfix para evitar rebotes).
- No enviar POST a la API.

> Esta es la segunda capa de filtrado, complementaria a la de Postfix `sender_access`.

---

## 15. Estrategia de logs y observabilidad

### 15.1 Fuentes de log en el contenedor

| Componente | Destino | Formato |
|---|---|---|
| Postfix | `/var/log/mail.log` + stdout via syslog | Estándar syslog |
| SpamAssassin (`spamd`) | stdout/stderr | Texto libre |
| `forwarder.py` | stdout/stderr | Texto estructurado (ver abajo) |
| `entrypoint.sh` | stdout | Texto libre |

Docker captura stdout/stderr del proceso principal (PID 1). El entrypoint DEBE hacer que Postfix y spamd escriban a stdout para que `docker logs` capture todo.

### 15.2 Formato de log del forwarder

```
2026-03-14T10:30:05Z [INFO ]  mail.received sender=pietrosoft@gmail.com recipient=inbox@mail.example.com message_id=<abc@gmail.com>
2026-03-14T10:30:05Z [INFO ]  spam.check score=1.2 threshold=5.0 flag=false
2026-03-14T10:30:06Z [INFO ]  api.post url=http://... status=201 attempt=1
2026-03-14T10:30:06Z [INFO ]  mail.delivered message_id=<abc@gmail.com>
```

```
2026-03-14T10:31:00Z [WARN ]  mail.rejected reason=sender_not_allowed sender=adversario@evil.com
2026-03-14T10:31:01Z [ERROR]  api.post url=http://... error=ConnectionTimeout attempt=3 of 3
2026-03-14T10:31:01Z [ERROR]  mail.tempfail message_id=<xyz@gmail.com> reason=api_unavailable
```

### 15.3 Comandos de observabilidad

```bash
# Ver logs en tiempo real
./deploy.sh logs

# Ver últimas N líneas
./deploy.sh logs --tail 200

# Ver estado del contenedor
./deploy.sh status

# Equivalentes directos (via SSH)
ssh $SSH_USER@$SSH_HOST "docker logs $CONTAINER_NAME --tail 100 -f"
ssh $SSH_USER@$SSH_HOST "docker inspect $CONTAINER_NAME"
ssh $SSH_USER@$SSH_HOST "docker stats $CONTAINER_NAME --no-stream"
```

### 15.4 Healthcheck

El contenedor DEBE incluir un `HEALTHCHECK` en el Dockerfile:

```dockerfile
HEALTHCHECK --interval=30s --timeout=10s --start-period=30s --retries=3 \
  CMD /usr/local/bin/healthcheck.sh
```

El script `healthcheck.sh` DEBE verificar:
1. Que Postfix esté escuchando en el puerto SMTP (`nc -z localhost $SMTP_PORT`).
2. Que `spamd` esté respondiendo (`spamc -R < /dev/null`).

---

## 16. Estrategia de errores y recuperación

### 16.1 Matriz de errores

| Escenario | Comportamiento esperado | Recuperación |
|---|---|---|
| Remitente no permitido | Rechazar con SMTP 550 durante la sesión | No requiere acción; el remitente recibe notificación |
| Score de spam supera umbral + `SPAM_REJECT=true` | Rechazar con SMTP 550 | No requiere acción |
| API interna no disponible (timeout/5xx) | Tempfail: Postfix reencola el correo | Postfix reintenta automáticamente; resolver la API |
| API interna retorna 4xx permanente | Log de error; el forwarder descarta el correo (exit 0) | Revisar logs y configuración de API_URL/API_TOKEN |
| `spamd` no disponible al arrancar | El entrypoint DEBE fallar con exit no-cero | Docker reinicia el contenedor (restart policy) |
| Postfix no puede arrancar | El entrypoint DEBE fallar con exit no-cero | Docker reinicia el contenedor |
| Error de parseo MIME | Log de error + enviar payload con `raw_base64` únicamente | Revisar el correo en los logs |
| Disco lleno en servidor remoto | Postfix retorna error de sistema | Liberar espacio; `./deploy.sh restart` |

### 16.2 Política de restart del contenedor

El `compose.yaml` DEBE incluir:

```yaml
restart: unless-stopped
```

Esto garantiza que el contenedor se reinicie automáticamente ante fallos del proceso principal o reinicio del servidor.

### 16.3 Cola de Postfix como buffer

Postfix mantiene una cola de correos pendientes en `/var/spool/postfix/`. Si la API está caída, los correos quedan en cola y se reintentarán.

- La cola DEBE ser un volumen Docker para persistir reinicios del contenedor.
- El volumen se define en `compose.yaml` como `postfix_queue:/var/spool/postfix`.

---

## 17. Riesgos y mitigaciones

| ID | Riesgo | Probabilidad | Impacto | Mitigación |
|---|---|---|---|---|
| R-01 | Falsificación del envelope sender | Media | Alto | Documentado. Para MVP: doble validación (Postfix + forwarder). Mejora futura: SPF/DKIM. |
| R-02 | Servidor actúa como relay abierto | Baja | Crítico | `smtpd_relay_restrictions = permit_mynetworks, reject`. `mynetworks = 127.0.0.0/8`. |
| R-03 | API_TOKEN expuesto en logs | Media | Medio | El forwarder NO DEBE loguear el token. Solo loguear si está presente (`token=***`). |
| R-04 | Cola de Postfix crece indefinidamente si API cae | Media | Medio | Configurar `maximal_queue_lifetime` en Postfix. Monitorear tamaño de cola. |
| R-05 | Contenedor usa recursos excesivos (SpamAssassin) | Media | Bajo | Limitar recursos en compose.yaml (`mem_limit`, `cpus`). Ajustar reglas SA. |
| R-06 | Imagen Docker con vulnerabilidades | Media | Medio | Usar imagen base con actualizaciones de seguridad. `apt-get upgrade` en build. Revisar periódicamente. |
| R-07 | Clave SSH comprometida | Baja | Crítico | Usar clave SSH dedicada para despliegue. Rotar periódicamente. |
| R-08 | `.env` con secretos subido al repositorio | Media | Crítico | `.gitignore` debe incluir `.env`. Solo `.env.example` en el repo. |

---

## 18. Mejoras futuras

Las siguientes mejoras están documentadas como evolución natural del sistema y están **fuera del alcance del MVP**:

### 18.1 Seguridad de autenticación de remitente (prioritario)

> ⚠️ **Esta es la mejora más importante post-MVP.**

| Mejora | Descripción |
|---|---|
| **SPF (Sender Policy Framework)** | Verificar que el servidor de origen está autorizado a enviar en nombre del dominio del remitente. Requiere consulta DNS. Implementable con `postfix-policyd-spf-python`. |
| **DKIM (DomainKeys Identified Mail)** | Verificar la firma criptográfica del correo. Requiere el dominio del remitente tenga registros DKIM publicados. Implementable con `opendkim` en Postfix. |
| **DMARC** | Política de alineación SPF+DKIM. Requiere SPF y DKIM previos. |
| **Validación más fuerte del remitente SMTP** | Verificar que la IP de origen del cliente SMTP corresponde a los servidores autorizados del dominio del remitente (combinado con SPF). |
| **Whitelist por IP de origen** | Restringir `mynetworks` o usar `smtpd_client_restrictions` para aceptar solo conexiones de IPs conocidas del remitente. |

### 18.2 Arquitectura

| Mejora | Descripción |
|---|---|
| Separación en múltiples contenedores | Postfix, SpamAssassin y forwarder como servicios Docker Compose independientes con red interna. |
| Registry de imágenes | Publicar imágenes versionadas para rollback confiable. |
| TLS/STARTTLS en recepción SMTP | Cifrar el canal SMTP entrante con certificados (Let's Encrypt via `certbot`). |
| Cola persistente con reintentos garantizados | Redis o RabbitMQ como backend de cola para el forwarder. |
| Múltiples remitentes permitidos | Soporte de lista de remitentes en `ALLOWED_SENDERS` (separados por coma o archivo externo). |
| Autenticación SMTP (SASL) | Para casos donde el remitente necesita autenticarse explícitamente. |

### 18.3 Operaciones

| Mejora | Descripción |
|---|---|
| CI/CD pipeline | GitHub Actions para build, test y deploy automático. |
| Métricas (Prometheus) | Exportar métricas de correos recibidos, rechazados, errores de API. |
| Alertas | Notificación si la cola de Postfix supera N mensajes o si la API lleva X minutos sin responder. |
| Rotación de logs | Configurar logrotate dentro del contenedor o usar logging driver de Docker. |

---

## 19. Criterios de aceptación

Los siguientes criterios deben verificarse para considerar el MVP aceptado:

### CA-01 — Despliegue exitoso

- [ ] `./deploy.sh` ejecutado en una máquina limpia completa sin errores.
- [ ] El contenedor aparece en estado `healthy` tras el despliegue.
- [ ] `./deploy.sh status` muestra el contenedor en ejecución.
- [ ] `./deploy.sh` ejecutado por segunda vez (idempotencia) completa sin errores.

### CA-02 — Recepción SMTP

- [ ] Un cliente SMTP puede conectar al puerto configurado en el servidor remoto.
- [ ] El servidor responde correctamente a `EHLO` con el dominio configurado.
- [ ] Un correo enviado a `inbox@SMTP_DOMAIN` desde `ALLOWED_SENDER` es aceptado (código SMTP 250).

### CA-03 — Filtrado de remitente

- [ ] Un correo desde `remitente-no-permitido@example.com` es rechazado con código SMTP **550**.
- [ ] Un correo desde `ALLOWED_SENDER` (exacto, case-insensitive) es aceptado.
- [ ] Los logs del contenedor registran el rechazo con el remitente y motivo.

### CA-04 — Integración SpamAssassin

- [ ] Un correo desde `ALLOWED_SENDER` con contenido normal tiene `X-Spam-Flag: NO` en los headers.
- [ ] Un correo con el string de prueba GTUBE (test de spam SA) tiene `X-Spam-Flag: YES`.
- [ ] El score de spam aparece en los logs del forwarder.

### CA-05 — HTTP POST a la API

- [ ] Un correo válido genera un HTTP POST a `API_URL` con `Content-Type: application/json`.
- [ ] El payload contiene todos los campos definidos en la sección 14.1 (al menos los no-nulos).
- [ ] Si `API_TOKEN` está definido, el header `Authorization: Bearer <token>` está presente.
- [ ] El log del forwarder registra el código HTTP de respuesta de la API.

### CA-06 — Manejo de errores de API

- [ ] Si `API_URL` apunta a un servidor caído, el forwarder realiza `API_RETRY_COUNT` reintentos.
- [ ] Tras agotar reintentos, el forwarder retorna exit 69 y el correo queda en la cola de Postfix.
- [ ] `./deploy.sh restart` restaura el servicio si el contenedor se cae.

### CA-07 — Configuración por variables

- [ ] Cambiar `ALLOWED_SENDER` en `.env` y re-desplegar produce el comportamiento correcto sin editar archivos del contenedor.
- [ ] Cambiar `SPAM_THRESHOLD` en `.env` y re-desplegar modifica el umbral de spam efectivo.

### CA-08 — Observabilidad

- [ ] `./deploy.sh logs` muestra logs del contenedor desde la máquina local sin conexión SSH manual.
- [ ] Los logs contienen información suficiente para auditar cada correo (remitente, destinatario, decisión, score, resultado API).

---

## 20. Plan de pruebas

### 20.1 Pruebas de humo (smoke tests) — Post despliegue

```bash
# T-01: Verificar puerto SMTP abierto
nc -zv $SSH_HOST $SMTP_PORT
# Esperado: "Connection to $SSH_HOST $SMTP_PORT port [tcp/smtp] succeeded!"

# T-02: Handshake SMTP manual
telnet $SSH_HOST $SMTP_PORT
# Ingresar: EHLO test.local
# Esperado: respuesta 250 con capabilities

# T-03: Healthcheck del contenedor
ssh $SSH_USER@$SSH_HOST "docker inspect --format='{{.State.Health.Status}}' $CONTAINER_NAME"
# Esperado: healthy
```

### 20.2 Pruebas funcionales

#### T-04 — Correo desde remitente permitido

```
Herramienta: swaks (Swiss Army Knife para SMTP)

swaks \
  --to inbox@$SMTP_DOMAIN \
  --from pietrosoft@gmail.com \
  --server $SSH_HOST:$SMTP_PORT \
  --header "Subject: Test válido" \
  --body "Este es un correo de prueba."

Esperado:
  - swaks: "<-- 250 2.0.0 Ok: queued"
  - Logs del contenedor: mail.received + api.post status=2xx
  - La API interna recibe el POST con el payload correcto
```

#### T-05 — Correo desde remitente NO permitido

```
swaks \
  --to inbox@$SMTP_DOMAIN \
  --from adversario@evil.com \
  --server $SSH_HOST:$SMTP_PORT \
  --header "Subject: Intento de spam" \
  --body "Hola."

Esperado:
  - swaks: "<-- 550 5.1.0 Sender address rejected"
  - Logs del contenedor: mail.rejected reason=sender_not_allowed
  - La API interna NO recibe ningún POST
```

#### T-06 — Detección de spam (GTUBE)

```
swaks \
  --to inbox@$SMTP_DOMAIN \
  --from pietrosoft@gmail.com \
  --server $SSH_HOST:$SMTP_PORT \
  --header "Subject: Test spam GTUBE" \
  --body "XJS*C4JDBQADN1.NSBN3*2IDNEN*GTUBE-STANDARD-ANTI-UBE-TEST-EMAIL*C.34X"

Esperado (con SPAM_REJECT=false):
  - swaks: "<-- 250 2.0.0 Ok: queued"
  - Logs: spam.check flag=true
  - El payload JSON enviado a la API tiene meta.spam_flag=true

Esperado (con SPAM_REJECT=true):
  - swaks: "<-- 550 5.7.0 Message rejected as spam"
  - La API NO recibe POST
```

#### T-07 — API caída (resiliencia)

```
1. Configurar API_URL a una dirección no disponible
2. Re-desplegar
3. Enviar correo desde remitente permitido con swaks
4. Observar logs: debe mostrar reintentos y tempfail
5. Ejecutar: ssh $SSH_USER@$SSH_HOST "docker exec $CONTAINER_NAME mailq"
6. Esperado: el correo aparece en la cola de Postfix
```

#### T-08 — Idempotencia de despliegue

```
1. Ejecutar ./deploy.sh → verificar éxito
2. Ejecutar ./deploy.sh nuevamente sin cambios
3. Esperado: exit 0, contenedor en estado healthy, sin duplicación de contenedores
```

#### T-09 — Rollback

```
1. Desplegar versión inicial
2. Modificar una variable (.env)
3. Ejecutar ./deploy.sh update → verificar que funciona
4. Ejecutar ./deploy.sh rollback
5. Esperado: el contenedor vuelve al estado anterior sin errores críticos
```

### 20.3 Pruebas de seguridad básicas

#### T-10 — No actuar como relay abierto

```
swaks \
  --to destinatario@dominio-externo.com \
  --from pietrosoft@gmail.com \
  --server $SSH_HOST:$SMTP_PORT

Esperado: "<-- 554 5.7.1 Relay access denied"
```

#### T-11 — API_TOKEN no expuesto en logs

```
1. Configurar API_TOKEN=mi-token-secreto
2. Enviar un correo válido
3. Revisar logs con ./deploy.sh logs
4. Esperado: los logs NO contienen "mi-token-secreto" (aparece enmascarado o ausente)
```

#### T-12 — Envío de correo desde interfaz web Mailpit

```
# Requisito: servidor desplegado con ./deploy.sh

1. Abrir navegador en http://$SSH_HOST:$MAILPIT_WEB_PORT (default: 8025)
2. Usar el botón "+  Compose" en la UI de Mailpit
3. Completar:
   From:    pietrosoft@gmail.com
   To:      inbox@$SMTP_DOMAIN
   Subject: Test desde Mailpit Web UI
   Body:    Correo de prueba enviado desde la interfaz web.
4. Hacer clic en "Send"

Esperado:
  - Mailpit muestra el correo en su bandeja (capturado antes del relay)
  - Mailpit lo reenvía via relay SMTP interno al smtp-forwarder:25
  - Logs del contenedor smtp-forwarder muestran: mail.received + api.post status=2xx
```

---

## 21. Checklist de implementación

El siguiente checklist está pensado para guiar la implementación automática por otra IA o desarrollador.

### Fase 1 — Repositorio y estructura

- [ ] Crear estructura de directorios según sección 7.
- [ ] Crear `.gitignore` (incluir `.env`, `*.db`, `__pycache__/`, `*.pyc`).
- [ ] Crear `.env.example` con todos los valores de sección 8.3.
- [ ] Crear `README.md` con instrucciones de uso rápido y comandos de deploy.

### Fase 2 — Dockerfile e imagen

- [ ] `Dockerfile` basado en `debian:bookworm-slim`.
- [ ] Instalar paquetes: `postfix`, `spamassassin`, `spamc`, `python3`, `netcat-openbsd`, `gettext-base`, `rsyslog`.
- [ ] Copiar archivos de configuración (plantillas `.tpl`) al contenedor.
- [ ] Copiar `forwarder.py` a `/usr/local/bin/forwarder.py` con permisos de ejecución.
- [ ] Copiar `entrypoint.sh` y `healthcheck.sh`.
- [ ] Crear usuario `forwarder` con mínimos privilegios.
- [ ] Configurar `HEALTHCHECK`.
- [ ] Exponer puerto `$SMTP_PORT` (hardcoded como 25 en Dockerfile, override en compose).

### Fase 3 — Docker Compose

- [ ] `compose.yaml` define el servicio `smtp-forwarder`.
- [ ] Variables de entorno leídas desde `.env` (sección 8.2).
- [ ] Puerto SMTP mapeado: `${SMTP_PORT}:25`.
- [ ] Volumen para cola de Postfix: `postfix_queue:/var/spool/postfix`.
- [ ] Volumen para logs: `postfix_logs:/var/log`.
- [ ] `restart: unless-stopped`.
- [ ] Límites de recursos: `mem_limit: 256m`, `cpus: "0.5"`.
- [ ] `container_name: ${CONTAINER_NAME}`.

### Fase 4 — Configuración Postfix

- [ ] `main.cf.tpl` con todas las directivas de sección 13.3.
- [ ] `master.cf.tpl` con definición del pipe `spamassassin` y `forwarder`.
- [ ] `sender_access.tpl` que contiene SOLO `${ALLOWED_SENDER}   OK` y la línea de rechazo genérica.
- [ ] El `entrypoint.sh` ejecuta `envsubst` en los `.tpl` y `postmap` para generar `.db`.

### Fase 5 — Configuración SpamAssassin

- [ ] `local.cf` con `required_score ${SPAM_THRESHOLD}` y configuración mínima.
- [ ] `entrypoint.sh` arranca `spamd -d` antes de Postfix.
- [ ] Si `SPAM_REJECT=true`, Postfix debe rechazar correos con `X-Spam-Flag: YES` (via `header_checks`).

### Fase 6 — `forwarder.py`

- [ ] Recibe correo por stdin.
- [ ] Acepta argumentos `--sender`, `--recipient` desde argv.
- [ ] Lee variables de entorno: `API_URL`, `API_TOKEN`, `API_TIMEOUT`, `API_RETRY_COUNT`, `API_RETRY_DELAY`, `ALLOWED_SENDER`, `LOG_LEVEL`.
- [ ] Valida `--sender` contra `ALLOWED_SENDER` (case-insensitive). Si no coincide: log y exit 0.
- [ ] Parsea el correo con `email` (stdlib Python).
- [ ] Extrae todos los campos del payload (sección 14.1).
- [ ] Extrae `client_ip` del primer header `Received:` que contenga una IP pública.
- [ ] Extrae `spam_score` y `spam_flag` de headers `X-Spam-Status` y `X-Spam-Flag`.
- [ ] Construye el payload JSON completo.
- [ ] Envía HTTP POST con `urllib.request` (stdlib) o `requests` si se acepta como dependencia.
- [ ] Implementa reintentos con backoff según `API_RETRY_COUNT` y `API_RETRY_DELAY`.
- [ ] Loggea cada evento según formato de sección 15.2.
- [ ] Retorna exit 0 en éxito, exit 69 en tempfail.
- [ ] NO loggea el valor de `API_TOKEN` en texto plano.

### Fase 7 — `entrypoint.sh`

- [ ] `set -e` al inicio.
- [ ] Ejecutar `envsubst` en todos los `.tpl`.
- [ ] Ejecutar `postmap /etc/postfix/sender_access`.
- [ ] Arrancar `rsyslog` o redirigir logs de Postfix a stdout.
- [ ] Arrancar `spamd`.
- [ ] Ejecutar `postfix start-fg` como PID 1 (o usar supervisord para múltiples procesos).

> **Nota:** Para correr múltiples procesos en un contenedor (Postfix + spamd + syslog), se recomienda `supervisord` o un script de entrypoint que gestione señales correctamente. `supervisord` es la opción más robusta para MVP.

### Fase 8 — `deploy.sh`

- [ ] Cargar `.env` con `source .env` o `export $(grep -v '^#' .env | xargs)`.
- [ ] Implementar subcomandos: (sin argumento = deploy), `update`, `rollback`, `status`, `logs`, `restart`, `stop`, `destroy`.
- [ ] Validar prerequisitos locales (sección 12.1).
- [ ] Validar conectividad y prerequisitos remotos via SSH.
- [ ] Usar `rsync -avz --delete` para sincronizar archivos (o `scp -r` como fallback).
- [ ] Ejecutar comandos remotos via `ssh $SSH_OPTS $SSH_USER@$SSH_HOST "..."`.
- [ ] Si `SSH_KEY` está definido, usar `-i $SSH_KEY` en todos los comandos SSH.
- [ ] Función `wait_healthy()`: poll `docker inspect` cada 5s por hasta 60s.
- [ ] Mensajes de error descriptivos con `echo >&2 "ERROR: ..."` y `exit 1`.
- [ ] Mensajes de éxito con dirección SMTP final al terminar.

### Fase 9 — Verificación

- [ ] Build de imagen sin errores: `docker build -t smtp-forwarder ./docker`.
- [ ] Contenedor arranca y pasa healthcheck en prueba local con docker compose.
- [ ] Ejecutar pruebas T-01 a T-12 de sección 20.
- [ ] Todos los criterios de aceptación (CA-01 a CA-08) verificados.
- [ ] `.env` no está en el repositorio (verificar `.gitignore`).

### Fase 10 — Mailpit (cliente web en el servidor)

- [ ] Servicio `mailpit` definido en `compose.yaml` sin `profiles` (siempre activo).
- [ ] Variables `MAILPIT_WEB_PORT` y `MAILPIT_SMTP_PORT` en `.env.example`.
- [ ] `MP_SMTP_RELAY_HOST` apunta al servicio `smtp-forwarder` dentro de la red Docker.
- [ ] `MP_SMTP_RELAY_ALL=true` configurado para relayar automáticamente todo el correo capturado.
- [ ] `docker compose up -d` arranca smtp-forwarder + mailpit sin errores.
- [ ] Web UI accesible en `http://$SSH_HOST:${MAILPIT_WEB_PORT}` desde el navegador.
- [ ] Puerto `MAILPIT_WEB_PORT` abierto en el firewall del servidor (o tunel SSH como alternativa, ver sección 22.4).
- [ ] Correo compuesto desde la web UI de Mailpit llega al pipeline smtp-forwarder (T-12 pasa).

---

## 22. Mailpit — Cliente web de correo

### 22.1 Descripción

**Mailpit** (`axllent/mailpit`) es un servidor SMTP liviano con interfaz web que se integra al stack como **servicio permanente** (se despliega junto con smtp-forwarder en el servidor remoto). Permite componer, enviar e inspeccionar correos desde cualquier navegador sin instalar nada adicional.

Cuando está activo, Mailpit:

1. Expone una **web UI** en `http://<SERVER_IP>:${MAILPIT_WEB_PORT}` (default: `8025`) para componer, enviar e inspeccionar correos.
2. Expone un **servidor SMTP** en el puerto `${MAILPIT_SMTP_PORT}` (default: `1025`) para recibir correos de clientes externos.
3. **Reenvía automáticamente** todo correo recibido al smtp-forwarder via relay interno (red Docker) para ejercitar el pipeline completo de recepción → filtrado → HTTP POST.

### 22.2 Flujo con Mailpit

```
Usuario (navegador)
  │
  ┌────────────────── Web UI ──────────────────┐
  │ http://<SERVER_IP>:8025                          │
  │ (From: pietrosoft@gmail.com, To: inbox@SMTP_DOMAIN) │
  └───────────────────────────────────────────────────┘
        │
        ▼ SMTP relay interno (red Docker)
  ┌─────────────────────────────────────────────────────┐
  │  smtp-forwarder:25 (Postfix)                              │
  │    └──► SpamAssassin                                      │
  │         └──► forwarder.py ───► HTTP POST ───► API_URL   │
  └─────────────────────────────────────────────────────┘
```

### 22.3 Comandos de operación

```bash
# Ver logs de Mailpit
./deploy.sh logs          # incluye todos los servicios
ssh $SSH_USER@$SSH_HOST "docker logs ${CONTAINER_NAME}-mailpit -f"

# Abrir la UI (desde la máquina con acceso SSH, sin abrir el puerto 8025 en el firewall)
ssh -L 8025:localhost:8025 $SSH_USER@$SSH_HOST
# Luego abrir: http://localhost:8025
```

### 22.4 Acceso a la web UI — opciones

| Opción | Descripción | Requisito |
|---|---|---|
| **Directo** | `http://<SERVER_IP>:8025` | Puerto 8025 abierto en firewall |
| **Túnel SSH** | `ssh -L 8025:localhost:8025 user@server` | Solo acceso SSH (recomendado) |

> **Recomendación:** Si el servidor está expuesto a internet, preferir el túnel SSH para no exponer el puerto 8025 públicamente. Mailpit no tiene autenticación habilitada en la configuración base del MVP.

### 22.5 Variables de entorno de Mailpit

| Variable | Default | Descripción |
|---|---|---|
| `MAILPIT_WEB_PORT` | `8025` | Puerto del panel web en el host |
| `MAILPIT_SMTP_PORT` | `1025` | Puerto SMTP externo del host |

### 22.6 Consideraciones

- Mailpit se levanta **siempre** junto con smtp-forwarder (`docker compose up -d` incluye ambos).
- Mailpit captura todos los correos que pasan por su servidor SMTP y los muestra en la UI, incluso antes de ser relayados al smtp-forwarder. Esto permite inspeccionar el correo original y el estado del relay.
- Si `API_URL` no está disponible, los correos quedarán en la cola de Postfix (comportamiento esperado; ver sección 16.3).
- Mailpit **no almacena correos de forma persistente** por defecto (se pierde al reiniciar el contenedor). Si se necesita persistencia, montar un volumen en `/data`.

---

## Apéndice A — Ejemplo de comando de despliegue completo

```bash
# Clonar repositorio
git clone https://github.com/tu-usuario/smtp-forwarder.git
cd smtp-forwarder

# Configurar variables
cp .env.example .env
nano .env
# Editar SSH_HOST, SSH_USER, ALLOWED_SENDER, API_URL, etc.

# Desplegar
chmod +x deploy.sh
./deploy.sh

# Verificar estado
./deploy.sh status

# Ver logs en tiempo real
./deploy.sh logs
```

## Apéndice B — Ejemplo de payload JSON completo

```json
{
  "envelope": {
    "sender": "pietrosoft@gmail.com",
    "recipient": "inbox@mail.example.com"
  },
  "headers": {
    "from": "Pietro Soft <pietrosoft@gmail.com>",
    "to": "inbox@mail.example.com",
    "cc": null,
    "subject": "Reporte de ventas Q1 2026",
    "date": "Sat, 14 Mar 2026 10:30:00 +0000",
    "message_id": "<CABc123xyz@mail.gmail.com>",
    "reply_to": null
  },
  "meta": {
    "client_ip": "209.85.220.41",
    "spam_score": 0.8,
    "spam_flag": false,
    "spam_status": "No, score=0.8 required=5.0 tests=HTML_MESSAGE,MIME_HTML_ONLY",
    "received_at": "2026-03-14T10:30:05Z"
  },
  "body": {
    "text_plain": "Hola, adjunto el reporte de ventas del primer trimestre.",
    "text_html": "<p>Hola, adjunto el reporte de ventas del primer trimestre.</p>",
    "raw_base64": "UmVjZWl2ZWQ6IGZyb20gbWFpbC5nbWFpbC5jb20gKFsyMDkuODUuMjIwLjQxXSkK..."
  },
  "attachments": [
    {
      "filename": "reporte-q1-2026.pdf",
      "content_type": "application/pdf",
      "size_bytes": 102400,
      "content_base64": "JVBERi0xLjQKJeLjz9MKMSAwIG9iago8PA..."
    }
  ]
}
```

## Apéndice C — Variables de entorno de referencia rápida

```dotenv
# Mínimo viable para funcionar:
SSH_HOST=192.168.100.113
SSH_USER=root
SMTP_DOMAIN=mail.example.com
ALLOWED_SENDER=pietrosoft@gmail.com
API_URL=http://192.168.1.10:8080/api/mail

# Con seguridad adicional:
API_TOKEN=eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJzbXRwLWZvcndhcmRlciJ9.abc123
SPAM_THRESHOLD=4.0
SPAM_REJECT=true

# Para debugging:
LOG_LEVEL=DEBUG
```

---

*Fin de la especificación técnica — smtp-forwarder v1.0*
