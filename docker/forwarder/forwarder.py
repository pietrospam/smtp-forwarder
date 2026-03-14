#!/usr/bin/env python3
"""
forwarder.py — SMTP to HTTP POST forwarder
===========================================
Recibe un correo electrónico completo por stdin (enviado por Postfix via pipe),
aplica filtrado de SpamAssassin, parsea el contenido MIME, construye un payload
JSON y lo envía a una API interna via HTTP POST.

Uso (invocado por Postfix master.cf):
    /usr/local/bin/forwarder.py --sender=<sender> --recipient=<recipient>

Exit codes:
    0   — Entrega exitosa (Postfix marca el mensaje como entregado)
    69  — EX_UNAVAILABLE — tempfail (Postfix reintentará la entrega)

SEGURIDAD: No loguear el valor de API_TOKEN en ningún caso.
"""

import argparse
import base64
import email
import email.policy
import json
import logging
import os
import re
import smtplib
import subprocess
import sys
import time
import urllib.error
import urllib.request
from datetime import datetime, timezone
from email.header import decode_header, make_header

# ─── Exit codes ──────────────────────────────────────────────────────────────
EX_OK          = 0   # Éxito
EX_UNAVAILABLE = 69  # Tempfail: Postfix reintentará

# ─── Configuración desde variables de entorno ────────────────────────────────
API_URL         = os.environ.get("API_URL", "")
API_TOKEN       = os.environ.get("API_TOKEN", "")
API_TIMEOUT     = int(os.environ.get("API_TIMEOUT", "10"))
API_RETRY_COUNT = int(os.environ.get("API_RETRY_COUNT", "3"))
API_RETRY_DELAY = int(os.environ.get("API_RETRY_DELAY", "5"))
ALLOWED_SENDER  = os.environ.get("ALLOWED_SENDER", "").strip().lower()
SPAM_THRESHOLD  = float(os.environ.get("SPAM_THRESHOLD", "5.0"))
SPAM_REJECT     = os.environ.get("SPAM_REJECT", "false").strip().lower() == "true"
LOG_LEVEL       = os.environ.get("LOG_LEVEL", "INFO").upper()

# Mailpit fallback: cuando la API no está disponible el correo se guarda aquí
MAILPIT_HOST    = os.environ.get("MAILPIT_HOST", "mailpit")
MAILPIT_PORT    = int(os.environ.get("MAILPIT_PORT", "1025"))
FALLBACK_HEADER = "X-Mailpit-Fallback"

# ─── Logging ─────────────────────────────────────────────────────────────────
logging.basicConfig(
    stream=sys.stderr,
    level=getattr(logging, LOG_LEVEL, logging.INFO),
    format="%(asctime)s [%(levelname)-5s]  %(message)s",
    datefmt="%Y-%m-%dT%H:%M:%SZ",
)
# Usar UTC para los timestamps de log
logging.Formatter.converter = time.gmtime
log = logging.getLogger("forwarder")


# ─── Utilidades ──────────────────────────────────────────────────────────────

def decode_mime_header(value: str | None) -> str | None:
    """Decodifica un header MIME encoded (=?utf-8?q?...?= etc.)."""
    if not value:
        return None
    try:
        return str(make_header(decode_header(value)))
    except Exception:
        return value


def extract_client_ip(msg: email.message.Message) -> str | None:
    """
    Extrae la IP del cliente SMTP del primer header Received: que contenga
    una dirección IP pública. Busca patrones como [203.0.113.42].
    """
    private_ranges = (
        "10.", "172.16.", "172.17.", "172.18.", "172.19.",
        "172.20.", "172.21.", "172.22.", "172.23.", "172.24.",
        "172.25.", "172.26.", "172.27.", "172.28.", "172.29.",
        "172.30.", "172.31.", "192.168.", "127.", "::1", "fe80"
    )
    received_headers = msg.get_all("Received", [])
    for received in received_headers:
        ips = re.findall(r"\[(\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3})\]", received)
        for ip in ips:
            if not any(ip.startswith(p) for p in private_ranges):
                return ip
    return None


def parse_spam_headers(msg: email.message.Message) -> tuple[float | None, bool, str | None]:
    """
    Extrae información de SpamAssassin de los headers del correo.
    Retorna: (spam_score, spam_flag, spam_status_str)
    """
    spam_flag   = False
    spam_score  = None
    spam_status = msg.get("X-Spam-Status")

    flag_header = msg.get("X-Spam-Flag", "").strip().upper()
    if flag_header == "YES":
        spam_flag = True

    if spam_status:
        # Formato: "No, score=1.2 required=5.0 tests=..."
        match = re.search(r"score=(-?\d+\.?\d*)", spam_status)
        if match:
            try:
                spam_score = float(match.group(1))
            except ValueError:
                pass

    # Intentar también X-Spam-Score header
    if spam_score is None:
        score_header = msg.get("X-Spam-Score", "").strip()
        if score_header:
            try:
                spam_score = float(score_header)
            except ValueError:
                pass

    return spam_score, spam_flag, spam_status


def extract_body(msg: email.message.Message) -> tuple[str | None, str | None]:
    """
    Extrae las partes text/plain y text/html del mensaje MIME.
    Retorna: (text_plain, text_html)
    """
    text_plain = None
    text_html  = None

    if msg.is_multipart():
        for part in msg.walk():
            ct = part.get_content_type()
            disposition = str(part.get("Content-Disposition", ""))
            # Ignorar adjuntos
            if "attachment" in disposition:
                continue
            if ct == "text/plain" and text_plain is None:
                try:
                    charset = part.get_content_charset() or "utf-8"
                    text_plain = part.get_payload(decode=True).decode(charset, errors="replace")
                except Exception as e:
                    log.warning("body.text_plain decode error: %s", e)
            elif ct == "text/html" and text_html is None:
                try:
                    charset = part.get_content_charset() or "utf-8"
                    text_html = part.get_payload(decode=True).decode(charset, errors="replace")
                except Exception as e:
                    log.warning("body.text_html decode error: %s", e)
    else:
        ct = msg.get_content_type()
        try:
            charset = msg.get_content_charset() or "utf-8"
            payload = msg.get_payload(decode=True)
            if payload:
                decoded = payload.decode(charset, errors="replace")
                if ct == "text/plain":
                    text_plain = decoded
                elif ct == "text/html":
                    text_html = decoded
        except Exception as e:
            log.warning("body decode error: %s", e)

    return text_plain, text_html


def extract_attachments(msg: email.message.Message) -> list[dict]:
    """
    Extrae adjuntos del mensaje MIME.
    Retorna lista de dicts con filename, content_type, size_bytes, content_base64.
    """
    attachments = []
    if not msg.is_multipart():
        return attachments

    for part in msg.walk():
        disposition = str(part.get("Content-Disposition", ""))
        if "attachment" not in disposition:
            continue

        filename = part.get_filename()
        if filename:
            filename = decode_mime_header(filename)

        ct = part.get_content_type()
        payload = part.get_payload(decode=True)

        if payload is None:
            continue

        attachments.append({
            "filename":       filename or "unnamed",
            "content_type":   ct,
            "size_bytes":     len(payload),
            "content_base64": base64.b64encode(payload).decode("ascii"),
        })

    return attachments


def run_spamassassin(raw_bytes: bytes) -> bytes:
    """
    Pasa el correo raw por spamc para que SpamAssassin añada headers.
    Si spamc no está disponible o falla, devuelve el correo original con un warning.
    """
    try:
        result = subprocess.run(
            ["spamc"],
            input=raw_bytes,
            capture_output=True,
            timeout=30,
        )
        if result.returncode == 0:
            log.debug("spam.spamc success (exit 0)")
            return result.stdout
        else:
            log.warning(
                "spam.spamc exited with code %d: %s",
                result.returncode,
                result.stderr.decode("utf-8", errors="replace")[:200],
            )
            return raw_bytes
    except FileNotFoundError:
        log.warning("spam.spamc not found in PATH; skipping SpamAssassin filtering")
        return raw_bytes
    except subprocess.TimeoutExpired:
        log.warning("spam.spamc timeout (30s); skipping SpamAssassin filtering")
        return raw_bytes
    except Exception as e:
        log.warning("spam.spamc unexpected error: %s; skipping", e)
        return raw_bytes


def build_payload(
    envelope_sender: str,
    envelope_recipient: str,
    msg: email.message.Message,
    raw_bytes: bytes,
    client_ip: str | None,
    spam_score: float | None,
    spam_flag: bool,
    spam_status: str | None,
) -> dict:
    """Construye el payload JSON completo según la spec (sección 14.1)."""
    now_utc = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    # Extraer la parte local del destinatario (antes del @)
    recipient_clean = envelope_recipient.strip().lstrip("<").rstrip(">")
    mailbox = recipient_clean.split("@")[0] if "@" in recipient_clean else recipient_clean

    return {
        "envelope": {
            "sender":    envelope_sender,
            "recipient": envelope_recipient,
            "mailbox":   mailbox,
        },
        "headers": {
            "from":       decode_mime_header(msg.get("From")),
            "to":         decode_mime_header(msg.get("To")),
            "cc":         decode_mime_header(msg.get("Cc")),
            "subject":    decode_mime_header(msg.get("Subject")),
            "date":       msg.get("Date"),
            "message_id": msg.get("Message-ID"),
            "reply_to":   decode_mime_header(msg.get("Reply-To")),
        },
        "meta": {
            "client_ip":   client_ip,
            "spam_score":  spam_score,
            "spam_flag":   spam_flag,
            "spam_status": spam_status,
            "received_at": now_utc,
        },
        "body": {
            "text_plain": extract_body(msg)[0],
            "text_html":  extract_body(msg)[1],
            "raw_base64": base64.b64encode(raw_bytes).decode("ascii"),
        },
        "attachments": extract_attachments(msg),
    }


def send_post(payload: dict, message_id: str | None) -> int:
    """
    Envía el payload JSON a la API interna via HTTP POST con reintentos.
    Retorna el código HTTP de la última respuesta, o -1 en caso de error de red.
    """
    if not API_URL:
        log.error("api.post skipped: API_URL is not configured")
        return -1

    data = json.dumps(payload, ensure_ascii=False, default=str).encode("utf-8")

    headers = {
        "Content-Type":       "application/json",
        "X-Forwarder-Version": "1.0",
    }
    if API_TOKEN:
        headers["Authorization"] = f"Bearer {API_TOKEN}"
        log.debug("api.post token=*** (present)")
    if message_id:
        headers["X-Message-ID"] = message_id

    last_status = -1

    for attempt in range(1, API_RETRY_COUNT + 1):
        try:
            req = urllib.request.Request(
                url=API_URL,
                data=data,
                headers=headers,
                method="POST",
            )
            with urllib.request.urlopen(req, timeout=API_TIMEOUT) as resp:
                status = resp.status
                last_status = status
                log.info(
                    "api.post url=%s status=%d attempt=%d",
                    API_URL, status, attempt,
                )
                return status

        except urllib.error.HTTPError as e:
            last_status = e.code
            if 400 <= e.code < 500:
                # Error permanente del cliente: no reintentar
                log.error(
                    "api.post url=%s status=%d (permanent error) attempt=%d",
                    API_URL, e.code, attempt,
                )
                return e.code
            else:
                log.warning(
                    "api.post url=%s status=%d attempt=%d of %d",
                    API_URL, e.code, attempt, API_RETRY_COUNT,
                )

        except urllib.error.URLError as e:
            log.warning(
                "api.post url=%s error=ConnectionError reason=%s attempt=%d of %d",
                API_URL, e.reason, attempt, API_RETRY_COUNT,
            )

        except TimeoutError:
            log.warning(
                "api.post url=%s error=Timeout(%ds) attempt=%d of %d",
                API_URL, API_TIMEOUT, attempt, API_RETRY_COUNT,
            )

        except Exception as e:
            log.warning(
                "api.post url=%s error=%s attempt=%d of %d",
                API_URL, e, attempt, API_RETRY_COUNT,
            )

        if attempt < API_RETRY_COUNT:
            log.debug("api.post retrying in %ds...", API_RETRY_DELAY)
            time.sleep(API_RETRY_DELAY)

    log.error(
        "api.post url=%s all %d attempts failed, last_status=%d",
        API_URL, API_RETRY_COUNT, last_status,
    )
    return last_status


# ─── Main ─────────────────────────────────────────────────────────────────────

def main() -> int:
    parser = argparse.ArgumentParser(description="SMTP to HTTP POST forwarder")
    parser.add_argument("--sender",    required=True,  help="Envelope sender (MAIL FROM)")
    parser.add_argument("--recipient", required=True,  help="Envelope recipient (RCPT TO)")
    args = parser.parse_args()

    envelope_sender    = args.sender.strip()
    envelope_recipient = args.recipient.strip()

    # ── Leer correo raw desde stdin ─────────────────────────────────────────
    try:
        raw_bytes = sys.stdin.buffer.read()
    except Exception as e:
        log.error("stdin.read error: %s", e)
        return EX_UNAVAILABLE

    if not raw_bytes:
        log.error("stdin.read empty message; discarding")
        return EX_OK

    # ── Validación del envelope sender (segunda capa, tras Postfix) ─────────
    sender_normalized = envelope_sender.lower().lstrip("<").rstrip(">")
    if ALLOWED_SENDER and sender_normalized != ALLOWED_SENDER:
        log.warning(
            "mail.rejected reason=sender_not_allowed sender=%s allowed=%s",
            envelope_sender, ALLOWED_SENDER,
        )
        # Exit 0: descarte silencioso (Postfix no genera bounce)
        # El rechazo real ya ocurrió en la capa de smtpd_sender_restrictions.
        return EX_OK

    # ── Pasar por SpamAssassin ───────────────────────────────────────────────
    log.debug("spam.spamc sending %d bytes", len(raw_bytes))
    annotated_bytes = run_spamassassin(raw_bytes)

    # ── Parsear el mensaje MIME ──────────────────────────────────────────────
    try:
        msg = email.message_from_bytes(annotated_bytes, policy=email.policy.compat32)
    except Exception as e:
        log.error("mime.parse error: %s; using raw only", e)
        # Aun así intentar enviar el raw
        msg = email.message.Message()

    message_id = msg.get("Message-ID", "")

    # Detectar loop: el correo ya fue guardado en Mailpit como fallback
    # y Mailpit lo está reenviando de vuelta. No llamar la API de nuevo.
    if msg.get(FALLBACK_HEADER) == "1":
        log.info("mail.fallback_received skipping_api message_id=%s", message_id)
        return EX_OK

    log.info(
        "mail.received sender=%s recipient=%s message_id=%s",
        envelope_sender, envelope_recipient, message_id,
    )

    # ── Extraer headers de SpamAssassin ─────────────────────────────────────
    spam_score, spam_flag, spam_status = parse_spam_headers(msg)

    log.info(
        "spam.check score=%s threshold=%s flag=%s",
        spam_score, SPAM_THRESHOLD, spam_flag,
    )

    # ── Aplicar SPAM_REJECT si está configurado ──────────────────────────────
    if SPAM_REJECT and spam_flag:
        log.info(
            "mail.rejected reason=spam_threshold sender=%s score=%s message_id=%s",
            envelope_sender, spam_score, message_id,
        )
        return EX_OK  # Descartar silenciosamente (el rechazo activo no es posible aquí)

    # ── Extraer IP del cliente ───────────────────────────────────────────────
    client_ip = extract_client_ip(msg)

    # ── Construir payload ────────────────────────────────────────────────────
    try:
        payload = build_payload(
            envelope_sender    = envelope_sender,
            envelope_recipient = envelope_recipient,
            msg                = msg,
            raw_bytes          = annotated_bytes,
            client_ip          = client_ip,
            spam_score         = spam_score,
            spam_flag          = spam_flag,
            spam_status        = spam_status,
        )
    except Exception as e:
        log.error("payload.build error: %s; using minimal payload", e)
        payload = {
            "envelope": {"sender": envelope_sender, "recipient": envelope_recipient},
            "headers":  {},
            "meta":     {"received_at": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
                         "spam_score": spam_score, "spam_flag": spam_flag,
                         "spam_status": spam_status, "client_ip": None},
            "body":     {"text_plain": None, "text_html": None,
                         "raw_base64": base64.b64encode(annotated_bytes).decode("ascii")},
            "attachments": [],
        }

    # ── Enviar HTTP POST ─────────────────────────────────────────────────────
    http_status = send_post(payload, message_id)

    # ── Determinar exit code ─────────────────────────────────────────────────
    if http_status is not None and 200 <= http_status < 300:
        log.info("mail.delivered message_id=%s", message_id)
        return EX_OK
    elif http_status is not None and 400 <= http_status < 500:
        # Error permanente (configuración, autenticación): descartar para no
        # saturar la cola de Postfix con reintentos infinitos.
        log.error(
            "mail.discarded reason=api_permanent_error status=%d message_id=%s",
            http_status, message_id,
        )
        return EX_OK
    else:
        # Error temporal (5xx, timeout, red): intentar guardar en Mailpit como fallback
        log.error(
            "mail.tempfail reason=api_unavailable status=%s message_id=%s",
            http_status, message_id,
        )
        if send_to_mailpit_fallback(annotated_bytes, envelope_sender, envelope_recipient, message_id):
            log.info("mail.fallback_ok message_id=%s — guardado en Mailpit", message_id)
            return EX_OK  # Postfix considera entregado, no genera bounce
        return EX_UNAVAILABLE


def send_to_mailpit_fallback(raw_bytes: bytes, sender: str, recipient: str, message_id: str | None) -> bool:
    """
    Reenvía el correo a Mailpit via SMTP cuando la API no está disponible.
    Agrega X-Mailpit-Fallback: 1 para que el forwarder detecte el loop
    y no reintente la API cuando Mailpit lo reenvíe de vuelta.
    """
    if not MAILPIT_HOST:
        return False
    try:
        msg = email.message_from_bytes(raw_bytes)
        del msg[FALLBACK_HEADER]  # Eliminar si ya existe (idempotente)
        msg[FALLBACK_HEADER] = "1"
        modified_bytes = msg.as_bytes()
        with smtplib.SMTP(MAILPIT_HOST, MAILPIT_PORT, timeout=5) as smtp:
            smtp.sendmail(
                sender or "forwarder@localhost",
                [recipient],
                modified_bytes,
            )
        log.info(
            "mail.fallback_to_mailpit message_id=%s host=%s:%d",
            message_id, MAILPIT_HOST, MAILPIT_PORT,
        )
        return True
    except Exception as exc:
        log.error("mail.fallback_failed message_id=%s error=%s", message_id, exc)
        return False


if __name__ == "__main__":
    sys.exit(main())
