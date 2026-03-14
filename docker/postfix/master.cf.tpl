# Postfix master process configuration file (master.cf)
# NOTA: Este archivo es copiado directamente (no necesita envsubst).
#       Los ${sender} y ${recipient} son macros de Postfix, no variables de entorno.
#
# Format: service type  private unpriv  chroot  wakeup  maxproc command + args

# ─── Servicio SMTP (receptor) ─────────────────────────────────────────────────
smtp      inet  n       -       n       -       -       smtpd


# ─── Servicios internos de Postfix ───────────────────────────────────────────
pickup    unix  n       -       n       60      1       pickup
cleanup   unix  n       -       n       -       0       cleanup
qmgr      unix  n       -       n       300     1       qmgr
tlsmgr    unix  -       -       n       1000?   1       tlsmgr
rewrite   unix  -       -       n       -       -       trivial-rewrite
bounce    unix  -       -       n       -       0       bounce
defer     unix  -       -       n       -       0       bounce
trace     unix  -       -       n       -       0       bounce
verify    unix  -       -       n       -       1       verify
flush     unix  n       -       n       1000?   0       flush
proxymap  unix  -       -       n       -       -       proxymap
proxywrite unix -       -       n       -       1       proxymap
smtp      unix  -       -       n       -       -       smtp
relay     unix  -       -       n       -       -       smtp
showq     unix  n       -       n       -       -       showq
error     unix  -       -       n       -       -       error
retry     unix  -       -       n       -       -       error
discard   unix  -       -       n       -       -       discard
local     unix  -       n       n       -       -       local
virtual   unix  -       n       n       -       -       virtual
lmtp      unix  -       -       n       -       -       lmtp
anvil     unix  -       -       n       -       1       anvil
scache    unix  -       -       n       -       1       scache
postlog   unix-dgram n  -       n       -       1       postlogd

# ─── Forwarder: entrega final via pipe ────────────────────────────────────────
# Recibe el correo (con headers de SpamAssassin) y realiza el HTTP POST
forwarder unix  -       n       n       -       -       pipe
  flags=Rq user=forwarder argv=/usr/local/bin/forwarder-wrapper.sh --sender=${sender} --recipient=${recipient}
