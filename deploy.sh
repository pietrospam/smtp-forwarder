#!/usr/bin/env bash
# deploy.sh — Script de despliegue remoto automatizado para smtp-forwarder
# =========================================================================
# Uso:
#   ./deploy.sh              — Despliegue inicial completo (build + up)
#   ./deploy.sh update       — Actualizar: sync archivos + rebuild + recrear
#   ./deploy.sh rollback     — Rollback: recrea contenedor sin rebuild
#   ./deploy.sh status       — Estado del contenedor en el servidor remoto
#   ./deploy.sh logs [--tail N] — Logs en tiempo real
#   ./deploy.sh restart      — Reiniciar el contenedor
#   ./deploy.sh stop         — Detener el contenedor
#   ./deploy.sh destroy      — Eliminar contenedor e imagen
#
# Prereqs locales: bash, ssh, rsync (o scp), archivo .env en este directorio
# Prereqs remotos: Docker >= 24.0, Docker Compose plugin v2 (o docker-compose v1)
#
set -euo pipefail

# ─── Constantes ──────────────────────────────────────────────────────────────
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${SCRIPT_DIR}/.env"
DOCKER_SRC_DIR="${SCRIPT_DIR}/docker"
VERSION="1.0.0"

# Variable global para el comando de Docker Compose (detectado en check_remote_prereqs)
COMPOSE_CMD="docker compose"

# ─── Colores para output ─────────────────────────────────────────────────────
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

info()    { echo -e "${BLUE}[INFO ]${NC}  $*"; }
success() { echo -e "${GREEN}[OK   ]${NC}  $*"; }
warn()    { echo -e "${YELLOW}[WARN ]${NC}  $*"; }
error()   { echo -e "${RED}[ERROR]${NC}  $*" >&2; }
die()     { error "$*"; exit 1; }

# ─── Cargar .env ──────────────────────────────────────────────────────────────
load_env() {
    if [[ ! -f "${ENV_FILE}" ]]; then
        die "Archivo .env no encontrado en ${SCRIPT_DIR}.\n       Copia .env.example → .env y edita los valores."
    fi

    # Cargar variables (ignorar comentarios y líneas vacías)
    set -a
    # shellcheck source=/dev/null
    source "${ENV_FILE}"
    set +a

    # Aplicar defaults para variables con valor por defecto
    SSH_USER="${SSH_USER:-root}"
    SSH_PORT="${SSH_PORT:-22}"
    REMOTE_DIR="${REMOTE_DIR:-/opt/smtp-forwarder}"
    SMTP_PORT="${SMTP_PORT:-25}"
    API_TIMEOUT="${API_TIMEOUT:-10}"
    API_RETRY_COUNT="${API_RETRY_COUNT:-3}"
    API_RETRY_DELAY="${API_RETRY_DELAY:-5}"
    SPAM_THRESHOLD="${SPAM_THRESHOLD:-5.0}"
    SPAM_REJECT="${SPAM_REJECT:-false}"
    LOG_LEVEL="${LOG_LEVEL:-INFO}"
    CONTAINER_NAME="${CONTAINER_NAME:-smtp-forwarder}"
}

# ─── Construir opciones SSH ───────────────────────────────────────────────────
build_ssh_opts() {
    SSH_OPTS=(-p "${SSH_PORT}" -o StrictHostKeyChecking=no -o ConnectTimeout=10 -o BatchMode=yes)
    if [[ -n "${SSH_KEY:-}" ]]; then
        # Expandir ~ manualmente
        SSH_KEY="${SSH_KEY/#\~/$HOME}"
        if [[ ! -f "${SSH_KEY}" ]]; then
            die "SSH_KEY definida pero el archivo no existe: ${SSH_KEY}"
        fi
        SSH_OPTS+=(-i "${SSH_KEY}")
    fi
}

# ─── Alias para ejecutar comandos remotos ────────────────────────────────────
ssh_run() {
    ssh "${SSH_OPTS[@]}" "${SSH_USER}@${SSH_HOST}" "$@"
}

ssh_run_cd() {
    ssh_run "cd '${REMOTE_DIR}' && $*"
}

# ─── Verificar prerequisitos locales ─────────────────────────────────────────
check_local_prereqs() {
    info "Verificando prerequisitos locales..."

    command -v ssh &>/dev/null || die "'ssh' no encontrado en PATH. Instala openssh-client."

    # Verificar que al menos rsync o scp están disponibles
    if ! command -v rsync &>/dev/null && ! command -v scp &>/dev/null; then
        die "Ni 'rsync' ni 'scp' encontrados en PATH. Instala rsync o openssh-client."
    fi
    if ! command -v rsync &>/dev/null; then
        warn "'rsync' no encontrado; se usará scp como fallback (más lento)."
    fi

    # Variables requeridas en .env
    local missing=()
    [[ -z "${SSH_HOST:-}" ]]     && missing+=("SSH_HOST")
    [[ -z "${SSH_USER:-}" ]]     && missing+=("SSH_USER")
    [[ -z "${SMTP_DOMAIN:-}" ]]  && missing+=("SMTP_DOMAIN")
    [[ -z "${ALLOWED_SENDER:-}" ]] && missing+=("ALLOWED_SENDER")
    [[ -z "${API_URL:-}" ]]      && missing+=("API_URL")

    if [[ ${#missing[@]} -gt 0 ]]; then
        die "Variables requeridas no definidas en .env: ${missing[*]}"
    fi

    success "Prerequisitos locales OK."
}

# ─── Verificar prerequisitos remotos ─────────────────────────────────────────
check_remote_prereqs() {
    info "Verificando conectividad SSH a ${SSH_USER}@${SSH_HOST}:${SSH_PORT}..."

    if ! ssh "${SSH_OPTS[@]}" -o ConnectTimeout=5 "${SSH_USER}@${SSH_HOST}" "echo OK" &>/dev/null; then
        die "No se puede conectar por SSH a ${SSH_USER}@${SSH_HOST}:${SSH_PORT}.\n       Verifica SSH_HOST, SSH_USER, SSH_PORT y SSH_KEY."
    fi
    success "Conectividad SSH OK."

    info "Verificando Docker en el servidor remoto..."
    if ! ssh_run "command -v docker" &>/dev/null; then
        die "Docker no está instalado o no está en PATH en ${SSH_HOST}.\n       Instala Docker >= 24.0 en el servidor remoto."
    fi

    DOCKER_VERSION=$(ssh_run "docker --version" 2>/dev/null || echo "unknown")
    info "Docker remoto: ${DOCKER_VERSION}"

    # Verificar Docker Compose (plugin v2 preferido, v1 como fallback)
    info "Verificando Docker Compose en el servidor remoto..."
    if ssh_run "docker compose version" &>/dev/null 2>&1; then
        COMPOSE_CMD="docker compose"
        COMPOSE_VERSION=$(ssh_run "docker compose version" 2>/dev/null || echo "unknown")
        info "Docker Compose: ${COMPOSE_VERSION}"
    elif ssh_run "command -v docker-compose" &>/dev/null; then
        COMPOSE_CMD="docker-compose"
        warn "Usando docker-compose v1 (legacy). Se recomienda actualizar a Docker Compose plugin v2."
    else
        die "Docker Compose no encontrado en ${SSH_HOST}.\n       Instala Docker Compose plugin v2: https://docs.docker.com/compose/install/"
    fi

    # Verificar permisos de Docker
    if ! ssh_run "docker ps" &>/dev/null 2>&1; then
        die "El usuario '${SSH_USER}' no tiene permisos para ejecutar Docker.\n       Añade el usuario al grupo 'docker' o usa root."
    fi

    success "Prerequisitos remotos OK. Compose command: '${COMPOSE_CMD}'"
}

# ─── Sincronizar archivos al servidor ────────────────────────────────────────
sync_files() {
    local mode="${1:-full}"  # full | incremental
    info "Sincronizando archivos al servidor remoto (${mode})..."

    # Crear directorio remoto si no existe
    ssh_run "mkdir -p '${REMOTE_DIR}'"

    local rsync_opts=(-avz --delete -e "ssh ${SSH_OPTS[*]}")
    if [[ "${mode}" == "incremental" ]]; then
        rsync_opts=(-avz -e "ssh ${SSH_OPTS[*]}")
    fi

    if command -v rsync &>/dev/null; then
        rsync "${rsync_opts[@]}" \
            --exclude='.env' \
            --exclude='*.db' \
            --exclude='__pycache__' \
            --exclude='*.pyc' \
            "${DOCKER_SRC_DIR}/" \
            "${SSH_USER}@${SSH_HOST}:${REMOTE_DIR}/docker/"

        # Subir .env (por separado para mayor control)
        # Se copia tanto al directorio razíz como al subdirectorio docker/
        # porque docker compose corre desde docker/ y necesita .env allí
        rsync -avz -e "ssh ${SSH_OPTS[*]}" \
            "${ENV_FILE}" \
            "${SSH_USER}@${SSH_HOST}:${REMOTE_DIR}/.env"
        rsync -avz -e "ssh ${SSH_OPTS[*]}" \
            "${ENV_FILE}" \
            "${SSH_USER}@${SSH_HOST}:${REMOTE_DIR}/docker/.env"
    else
        # Fallback a scp
        warn "rsync no disponible, usando scp (más lento)..."
        scp -r -P "${SSH_PORT}" "${SSH_OPTS[@]}" \
            "${DOCKER_SRC_DIR}" \
            "${SSH_USER}@${SSH_HOST}:${REMOTE_DIR}/"
        scp -P "${SSH_PORT}" "${SSH_OPTS[@]}" \
            "${ENV_FILE}" \
            "${SSH_USER}@${SSH_HOST}:${REMOTE_DIR}/.env"
        scp -P "${SSH_PORT}" "${SSH_OPTS[@]}" \
            "${ENV_FILE}" \
            "${SSH_USER}@${SSH_HOST}:${REMOTE_DIR}/docker/.env"
    fi

    success "Archivos sincronizados."
}

# ─── Construir imagen Docker ──────────────────────────────────────────────────
build_image() {
    info "Construyendo imagen Docker en el servidor remoto (puede tardar varios minutos)..."
    ssh_run "cd '${REMOTE_DIR}/docker' && ${COMPOSE_CMD} build --no-cache"
    success "Imagen Docker construida."
}

build_image_incremental() {
    info "Reconstruyendo imagen Docker (build incremental)..."
    ssh_run "cd '${REMOTE_DIR}/docker' && ${COMPOSE_CMD} build"
    success "Imagen reconstruida."
}

# ─── Levantar contenedor ──────────────────────────────────────────────────────
compose_up() {
    local flags="${1:-}"
    info "Levantando contenedor..."
    ssh_run "cd '${REMOTE_DIR}/docker' && ${COMPOSE_CMD} up -d ${flags}"
    success "Contenedor iniciado."
}

# ─── Esperar a que el contenedor esté healthy ─────────────────────────────────
wait_healthy() {
    info "Esperando healthcheck del contenedor (máx. 90s)..."
    local max_wait=90
    local interval=5
    local elapsed=0

    while [[ ${elapsed} -lt ${max_wait} ]]; do
        local health_status
        health_status=$(ssh_run "docker inspect --format='{{.State.Health.Status}}' '${CONTAINER_NAME}'" 2>/dev/null || echo "not_found")

        case "${health_status}" in
            healthy)
                success "Contenedor '${CONTAINER_NAME}' está HEALTHY."
                return 0
                ;;
            unhealthy)
                error "Contenedor '${CONTAINER_NAME}' está UNHEALTHY."
                warn "Últimos logs del contenedor:"
                ssh_run "docker logs '${CONTAINER_NAME}' --tail 30" 2>&1 || true
                die "Healthcheck fallido. Revisa los logs con: ./deploy.sh logs"
                ;;
            starting|not_found|'')
                info "Estado: ${health_status:-desconocido}... esperando ${interval}s (${elapsed}/${max_wait}s)"
                ;;
            *)
                warn "Estado inesperado: ${health_status}"
                ;;
        esac

        sleep ${interval}
        elapsed=$((elapsed + interval))
    done

    error "Timeout esperando healthcheck después de ${max_wait}s."
    warn "Últimos logs del contenedor:"
    ssh_run "docker logs '${CONTAINER_NAME}' --tail 30" 2>&1 || true
    die "Despliegue incompleto: el contenedor no alcanzó estado healthy."
}

# ─── Subcomandos ─────────────────────────────────────────────────────────────

cmd_deploy() {
    info "=== smtp-forwarder v${VERSION} — Despliegue inicial ==="
    check_local_prereqs
    build_ssh_opts
    check_remote_prereqs
    sync_files "full"
    build_image
    compose_up
    wait_healthy
    echo ""
    success "=========================================================="
    success "  Despliegue completado exitosamente."
    success "  SMTP disponible en: ${SSH_HOST}:${SMTP_PORT}"
    success "  Estado:  ./deploy.sh status"
    success "  Logs:    ./deploy.sh logs"
    success "=========================================================="
}

cmd_update() {
    info "=== smtp-forwarder v${VERSION} — Actualización ==="
    check_local_prereqs
    build_ssh_opts
    check_remote_prereqs
    sync_files "incremental"
    compose_up "--build --force-recreate"
    wait_healthy
    success "Actualización completada. SMTP en ${SSH_HOST}:${SMTP_PORT}"
}

cmd_rollback() {
    info "=== smtp-forwarder v${VERSION} — Rollback ==="
    warn "AVISO: El rollback usa la imagen en cache del servidor."
    warn "Si no hay imagen previa en cache, el rollback fallará."
    build_ssh_opts
    info "Deteniendo contenedor..."
    ssh_run "cd '${REMOTE_DIR}/docker' && ${COMPOSE_CMD} down" || true
    info "Iniciando desde imagen en cache (sin rebuild)..."
    ssh_run "cd '${REMOTE_DIR}/docker' && ${COMPOSE_CMD} up -d --no-build"
    wait_healthy
    success "Rollback completado."
}

cmd_status() {
    build_ssh_opts
    info "=== Estado del contenedor '${CONTAINER_NAME}' ==="
    echo ""
    ssh_run "docker inspect '${CONTAINER_NAME}' --format='
Nombre:    {{.Name}}
Imagen:    {{.Config.Image}}
Estado:    {{.State.Status}}
Health:    {{.State.Health.Status}}
PID:       {{.State.Pid}}
Inicio:    {{.State.StartedAt}}
'" 2>/dev/null || warn "Contenedor no encontrado."

    echo ""
    info "--- Recursos ---"
    ssh_run "docker stats '${CONTAINER_NAME}' --no-stream --format 'CPU: {{.CPUPerc}}  Mem: {{.MemUsage}}'" 2>/dev/null || true

    echo ""
    info "--- Cola de Postfix ---"
    ssh_run "docker exec '${CONTAINER_NAME}' mailq 2>/dev/null | tail -5" 2>/dev/null || true
}

cmd_logs() {
    local tail_lines=100
    # Soporte para --tail N
    if [[ "${1:-}" == "--tail" && -n "${2:-}" ]]; then
        tail_lines="$2"
    fi
    build_ssh_opts
    info "Mostrando logs del contenedor '${CONTAINER_NAME}' (últimas ${tail_lines} líneas + follow)..."
    info "Presiona Ctrl+C para detener."
    echo ""
    ssh_run "docker logs '${CONTAINER_NAME}' --tail ${tail_lines} --follow" 2>&1
}

cmd_restart() {
    build_ssh_opts
    info "Reiniciando contenedor '${CONTAINER_NAME}'..."
    ssh_run "cd '${REMOTE_DIR}/docker' && ${COMPOSE_CMD} restart"
    success "Contenedor reiniciado."
}

cmd_stop() {
    build_ssh_opts
    info "Deteniendo contenedor '${CONTAINER_NAME}'..."
    ssh_run "cd '${REMOTE_DIR}/docker' && ${COMPOSE_CMD} stop"
    success "Contenedor detenido."
}

cmd_destroy() {
    build_ssh_opts
    warn "AVISO: Esto eliminará el contenedor y la imagen Docker."
    warn "Los volúmenes (cola de Postfix, logs) se mantienen."
    read -r -p "¿Confirmar? [s/N] " confirm
    if [[ "${confirm,,}" != "s" ]]; then
        info "Operación cancelada."
        exit 0
    fi
    info "Eliminando contenedor e imagen..."
    ssh_run "cd '${REMOTE_DIR}/docker' && ${COMPOSE_CMD} down --rmi all" || true
    success "Contenedor e imagen eliminados."
}

# ─── Ayuda ────────────────────────────────────────────────────────────────────
usage() {
    cat <<EOF
smtp-forwarder deploy script v${VERSION}

USO:
    ./deploy.sh [subcomando] [opciones]

SUBCOMANDOS:
    (sin argumento)          Despliegue inicial completo (build + up + healthcheck)
    update                   Actualizar: sync + rebuild + force-recreate
    rollback                 Rollback: recrear contenedor desde imagen en cache
    status                   Mostrar estado del contenedor
    logs [--tail N]          Mostrar logs en tiempo real (default: últimas 100 líneas)
    restart                  Reiniciar el contenedor
    stop                     Detener el contenedor
    destroy                  Eliminar contenedor e imagen (con confirmación)
    help                     Mostrar esta ayuda

CONFIGURACIÓN:
    Edita el archivo .env en el directorio del proyecto.
    Copia .env.example → .env para empezar.

EJEMPLOS:
    ./deploy.sh              # Despliegue completo
    ./deploy.sh update       # Actualizar tras cambios en .env o código
    ./deploy.sh logs --tail 200
    ./deploy.sh status

EOF
}

# ─── Entry point ──────────────────────────────────────────────────────────────
main() {
    local subcommand="${1:-deploy}"

    # Cargar .env para todos los comandos excepto help
    if [[ "${subcommand}" != "help" && "${subcommand}" != "--help" && "${subcommand}" != "-h" ]]; then
        load_env
    fi

    case "${subcommand}" in
        deploy|"")      cmd_deploy ;;
        update)         cmd_update ;;
        rollback)       cmd_rollback ;;
        status)         cmd_status ;;
        logs)           shift; cmd_logs "$@" ;;
        restart)        cmd_restart ;;
        stop)           cmd_stop ;;
        destroy)        cmd_destroy ;;
        help|--help|-h) usage ;;
        *)
            error "Subcomando desconocido: '${subcommand}'"
            usage
            exit 1
            ;;
    esac
}

main "$@"
