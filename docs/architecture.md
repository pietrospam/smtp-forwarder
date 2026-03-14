# Arquitectura — smtp-forwarder

## Diagrama de componentes

```
┌─────────────────────────────────────────────────────────────────────────┐
│  Servidor remoto Linux                                                  │
│  (configurable: SSH_HOST, SSH_USER, SSH_PORT)                           │
│                                                                         │
│  ┌───────────────────────────────────────────────────────────────────┐  │
│  │  Docker Container: smtp-forwarder                                 │  │
│  │  (supervisord como PID 1)                                         │  │
│  │                                                                   │  │
│  │  ┌──────────┐    ┌───────────────┐    ┌──────────────────────┐   │  │
│  │  │ rsyslog  │    │     spamd     │    │     forwarder.py     │   │  │
│  │  │(syslog → │    │ (SpamAssassin │    │  (Python 3, stdlib)  │   │  │
│  │  │ stdout)  │    │  daemon :783) │    │                      │   │  │
│  │  └──────────┘    └───────┬───────┘    └──────────┬───────────┘   │  │
│  │                          │ spamc                 │ HTTP POST      │  │
│  │  ┌───────────────────────┼───────────────────────┼─────────────┐  │  │
│  │  │         Postfix MTA   │                       │             │  │  │
│  │  │         (:25)         │                       │             │  │  │
│  │  │                       │                       │             │  │  │
│  │  │  [smtpd_sender_       ▼          [mailbox_    ▼             │  │  │
│  │  │   restrictions]  content via    transport=   pipe          │  │  │
│  │  │  sender_access    pipe ↑ ←      forwarder]                 │  │  │
│  │  │  hash map         spamc                                    │  │  │
│  │  └─────────────────────────────────────────────────────────────┘  │  │
│  │                                                                   │  │
│  │  Volúmenes Docker:                                                │  │
│  │    postfix_queue → /var/spool/postfix  (cola persistente)        │  │
│  │    postfix_logs  → /var/log            (logs persistentes)       │  │
│  └───────────────────────────────────────────────────────────────────┘  │
│                                          │                              │
└──────────────────────────────────────────┼──────────────────────────────┘
                                           │ HTTP POST JSON
                                           ▼
                              ┌──────────────────────────┐
                              │  API Interna             │
                              │  POST ${API_URL}         │
                              │  Auth: Bearer ${API_TOKEN}│
                              └──────────────────────────┘
```

## Flujo de un correo entrante

```
1. SMTP client conecta a :25
       │
       ▼
2. Postfix smtpd: EHLO / MAIL FROM / RCPT TO
       │
       ├── MAIL FROM no coincide con ALLOWED_SENDER
       │         └─► RECHAZO 550 "Sender address rejected" (fin)
       │
       ▼
3. Postfix acepta el correo (DATA)
       │
       ▼
4. mailbox_transport = forwarder
   Postfix pipe → forwarder.py --sender=X --recipient=Y
       │
       ▼
5. forwarder.py: validación de remitente (segunda capa, case-insensitive)
       │
       ├── sender != ALLOWED_SENDER → log warning + exit 0 (descarte)
       │
       ▼
6. forwarder.py: pipe raw mail → spamc → spamd (puerto 783)
       │  SpamAssassin añade:
       │    X-Spam-Status: Yes/No, score=N.N required=5.0 tests=...
       │    X-Spam-Flag: YES|NO
       │    X-Spam-Score: N.N
       │
       ▼
7. forwarder.py: parse MIME (headers, body text/plain + text/html, adjuntos)
       │
       ▼
8. forwarder.py: evaluar SPAM_REJECT + spam_flag
       │
       ├── SPAM_REJECT=true && spam_flag=true
       │         └─► log mail.rejected + exit 0 (descarte)
       │
       ▼
9. forwarder.py: construir payload JSON (spec sección 14.1)
       │
       ▼
10. forwarder.py: HTTP POST con reintentos (hasta API_RETRY_COUNT)
        │
        ├── API responde 2xx  → log mail.delivered + exit 0
        ├── API responde 4xx  → log error permanente + exit 0 (no reintenta)
        ├── API responde 5xx  → log + reintento → tempfail exit 69
        └── timeout/red error → log + reintento → tempfail exit 69
               │
               ▼ (exit 69)
11. Postfix: tempfail → encola para reintento automático
```

## Decisiones de diseño

### SpamAssassin integrado en forwarder.py (no via content_filter)

El diseño clásico Postfix `content_filter = spamassassin` re-inyecta el correo via SMTP a un segundo listener (puerto 10025). Esto introduce complejidad de configuración y riesgo de loops.

En lugar de eso, `forwarder.py` invoca `spamc` como subproceso local antes de parsear el correo. Ventajas:
- Configuración más simple (sin segundo listener ni riesgo de loop)
- SpamAssassin failure es graceful (log warning, continúa sin scoring)
- Todo el pipeline en un único componente observable

### Supervisord como PID 1

Un contenedor Docker necesita un PID 1 que gestione señales y procesos hijos correctamente. Supervisord cumple este rol para los tres procesos del contenedor (rsyslog, spamd, Postfix).

### Cola de Postfix como buffer de resiliencia

Si el HTTP POST a la API falla (exit 69), Postfix reencola el correo y lo reintenta automáticamente con backoff exponencial. Esto garantiza que un fallo transitorio de la API no cause pérdida de correos, sin necesidad de una cola externa (Redis, etc.).

## Estructura de configuración en el contenedor

```
/
├── etc/
│   ├── postfix/
│   │   ├── main.cf          ← generado desde main.cf.tpl via envsubst
│   │   ├── master.cf        ← copiado desde master.cf.tpl
│   │   ├── sender_access    ← generado desde sender_access.tpl via envsubst
│   │   └── sender_access.db ← compilado por postmap (generado en entrypoint)
│   ├── spamassassin/
│   │   └── local.cf         ← required_score reemplazado con SPAM_THRESHOLD
│   └── supervisor/
│       └── supervisord.conf ← configuración de supervisord (PID 1)
├── usr/local/bin/
│   ├── forwarder.py         ← script principal de forwarding
│   └── healthcheck.sh       ← script de healthcheck
└── entrypoint.sh            ← script de inicialización del contenedor
```
