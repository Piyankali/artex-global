#!/usr/bin/env bash
# ARTEX installation script: ① All Docker  ② Local compile and run
set -euo pipefail
cd "$(cd "$(dirname "$0")" && pwd)"

APP_VERSION="${ARTEX_VERSION:-v2.2.0}"

info(){ printf '\033[36m[*]\033[0m %s\n' "$*"; }
ok(){   printf '\033[32m[+]\033[0m %s\n' "$*"; }
warn(){ printf '\033[33m[!]\033[0m %s\n' "$*"; }
die(){  printf '\033[31m[x]\033[0m %s\n' "$*" >&2; exit 1; }
ask(){  local p="$1" d="${2:-}" a; read -rp "$p${d:+ [$d]}: " a; echo "${a:-$d}"; }
rand(){ head -c 18 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 24; }

is_android_termux(){
  [ "${PREFIX:-}" = "/data/data/com.termux/files/usr" ] || [ "$(uname -o 2>/dev/null)" = "Android" ]
}

ensure_termux_postgres(){
  local pgdata="${PREFIX:-/data/data/com.termux/files/usr}/var/lib/postgresql"
  local pglog="${PREFIX:-/data/data/com.termux/files/usr}/var/log/postgresql.log"                                   local db_host="$1" db_port="$2" db_user="$3" db_pass="$4" db_name="$5"

  command -v pg_ctl >/dev/null 2>&1 || die "PostgreSQL not found in Termux. Install it with: pkg install postgresql"
  mkdir -p "$pgdata" "$(dirname "$pglog")"

  if [ ! -f "$pgdata/PG_VERSION" ]; then
    info "Initializing Termux PostgreSQL data directory…"
    initdb -D "$pgdata" -U postgres --auth=trust >/dev/null
  fi

  if ! pg_isready -h "$db_host" -p "$db_port" >/dev/null 2>&1; then                                                   info "Starting Termux PostgreSQL…"
    pg_ctl -D "$pgdata" -l "$pglog" start >/dev/null                                                                fi

  pg_isready -h "$db_host" -p "$db_port" >/dev/null 2>&1 || die "PostgreSQL failed to listen on ${db_host}:${db_port}"

  if [ -n "$db_pass" ]; then
    psql -h "$db_host" -p "$db_port" -U postgres -v ON_ERROR_STOP=1 \                                                   -c "DO \$\$ BEGIN IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '${db_user}') THEN CREATE ROLE \"${db_user}\" WITH LOGIN SUPERUSER PASSWORD '${db_pass}'; ELSE ALTER ROLE \"${db_user}\" WITH LOGIN SUPERUSER PASSWORD '${db_pass}'; END IF; END \$\$;" >/dev/null
  else
    psql -h "$db_host" -p "$db_port" -U postgres -v ON_ERROR_STOP=1 \
      -c "DO \$\$ BEGIN IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '${db_user}') THEN CREATE ROLE \"${db_user}\" WITH LOGIN SUPERUSER; ELSE ALTER ROLE \"${db_user}\" WITH LOGIN SUPERUSER; END IF; END \$\$;" >/dev/null    fi

  if ! psql -h "$db_host" -p "$db_port" -U postgres -lqt | cut -d \| -f 1 | grep -qw "$db_name"; then
    psql -h "$db_host" -p "$db_port" -U postgres -v ON_ERROR_STOP=1 \
      -c "CREATE DATABASE \"${db_name}\" OWNER \"${db_user}\";" >/dev/null
  fi

  ok "Termux PostgreSQL ready (${db_user}@${db_host}:${db_port}/${db_name})"
}

patch_swc_wasm_termux(){
  local binding="node_modules/next-intl/node_modules/@swc/core/binding.js"
  npm install --no-save @swc/wasm@1.16.13
  if [ -f "$binding" ]; then
    node -e '
const fs = require("fs");
const p = process.argv[1];
let src = fs.readFileSync(p, "utf8");
src = src
  .replace(
    "throw new Error(\x27Failed to load native binding\x27, { cause: loadErrors })",
    "nativeBinding = require(\x27@swc/wasm\x27)"
  )
  .replace(
    "throw new Error(`Failed to load native binding`)",
    "nativeBinding = require(\x27@swc/wasm\x27)"
  );
fs.writeFileSync(p, src, "utf8");
' "$binding"
    ok "Patched @swc/core binding to use @swc/wasm for Android/Termux"
  fi
}

# ── Detect / auto-install docker environment ──────────────────
ensure_docker(){
  if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
    ok "Verified docker and docker compose"; return
  fi
  warn "docker / docker compose not found"
  if is_android_termux; then
    die "Docker is not supported natively in Termux. Choose option 2 and use existing PostgreSQL in Termux."
  fi
  case "$(uname -s)" in
    Linux)
      if [ "$(ask 'Install Docker automatically? (y/n)' y)" = y ]; then
        curl -fsSL https://get.docker.com | sh
        sudo usermod -aG docker "$USER" || true
        ok "Docker installation completed (re-login is required for the user group change to take effect without sudo)"
      else
        die "Please install docker manually and run again"
      fi ;;
    Darwin) die "On macOS, please install Docker Desktop: https://www.docker.com/products/docker-desktop/" ;;
    *)      die "Please install docker manually and run again" ;;
  esac
}

# ── ① All Docker ──────────────────────────────
install_docker(){
  ensure_docker
  if [ ! -f .env ]; then
    cp .env.example .env 2>/dev/null || true
    local pw key
    pw="$(ask 'Postgres password (press Enter to generate randomly)' "$(rand)")"
    key="$(ask 'ANTHROPIC_API_KEY (can be left blank and configured later in UI)' '')"
    sed -i.bak "s|^POSTGRES_PASSWORD=.*|POSTGRES_PASSWORD=${pw}|" .env
    sed -i.bak "s|^ANTHROPIC_API_KEY=.*|ANTHROPIC_API_KEY=${key}|" .env
    rm -f .env.bak
    ok "Created .env file (POSTGRES_PASSWORD configured)"
  else
    info "Using existing .env file as is"
  fi
  info "Pulling image and starting up…"
  docker compose pull || true
  if ! docker compose up -d; then
    warn "Failed to pull or start image ghcr.io/jiwoochris/artex-global (check whether ARTEX_TAG in .env is a published tag and if network access works)"
    warn "You can run this script again and choose \"2) Local run (go compile)\", or build via the README \"Compile single binary from source\" path"
    die "Failed to start Docker Compose (All Docker)"
  fi
  ok "Startup complete → http://localhost:8787"
  info "On first access, enter the \"setup token\" on the /setup screen to create an admin password"
  info "Check setup token: docker compose logs artex | grep -F '[auth]'   (default bind address is 127.0.0.1; change it with ARTEX_BIND in .env)"
  info "Check logs: docker compose logs -f artex"
}

# ── ② Local compile and run ────────────────────────────
install_local(){
  echo "Database setup method:"
  if is_android_termux; then
    echo "  1) Connect to / auto-start Termux PostgreSQL"
  else
    echo "  1) Connect to existing PostgreSQL"
    echo "  2) Start a PostgreSQL container with Docker (requires docker)"
  fi
  case "$(ask 'Select' 1)" in
    2)
      if is_android_termux; then
        die "Option 2 (Docker PostgreSQL) is not available in Termux. Select 1 to auto-start Termux PostgreSQL."
      fi
      ensure_docker
      local pw; pw="$(ask 'Postgres password (press Enter for random)' "$(rand)")"
      docker run -d --name artex-pg -p 5432:5432 \
        -e POSTGRES_USER=artex -e POSTGRES_PASSWORD="$pw" -e POSTGRES_DB=artex \
        -v artex-pg:/var/lib/postgresql/data postgres:16-alpine
      DB_HOST=127.0.0.1 DB_PORT=5432 DB_USER=artex DB_PASS="$pw" DB_NAME=artex DB_SSL=disable ;;
    *)
      DB_HOST="$(ask 'Database host' 127.0.0.1)"
      DB_PORT="$(ask 'Port' 5432)"
      DB_USER="$(ask 'User' artex)"
      DB_PASS="$(ask 'Password' '')"
      DB_NAME="$(ask 'Database name' artex)"
      DB_SSL="$(ask 'sslmode (disable/require)' disable)"
      if is_android_termux; then
        ensure_termux_postgres "$DB_HOST" "$DB_PORT" "$DB_USER" "$DB_PASS" "$DB_NAME"
      fi ;;
  esac

  cat > config.json <<JSON
{
  "database": {
    "host": "${DB_HOST}",
    "port": ${DB_PORT},
    "user": "${DB_USER}",
    "password": "${DB_PASS}",
    "dbname": "${DB_NAME}",
    "sslmode": "${DB_SSL}"
  }
}
JSON
  ok "Created config.json file"

  command -v go >/dev/null 2>&1 || die "Go not found. Please install Go (>=1.26) first: https://go.dev/dl/"
  ok "Go: $(go version)"

  if command -v npm >/dev/null 2>&1; then
    info "Building frontend static artifacts…"
    if is_android_termux; then
      (
        cd web
        npm ci
        patch_swc_wasm_termux
        NEXT_EXPORT=1 npx next build --webpack
      )
    else
      ( cd web && npm ci && npm run build:static )
    fi
    rm -rf server/webui/dist && mkdir -p server/webui && cp -r web/out server/webui/dist
    info "Compiling single binary (${APP_VERSION}) with embedded frontend…"
    CGO_ENABLED=0 go build -tags embedui -trimpath \
      -ldflags="-s -w -X main.version=${APP_VERSION}" \
      -o artex ./cmd/artex
  else
    warn "npm not found: compiling backend only without embedded frontend (run frontend separately with npm run dev)"
    CGO_ENABLED=0 go build -trimpath \
      -ldflags="-s -w -X main.version=${APP_VERSION}" \
      -o artex ./cmd/artex
  fi
  ok "Compilation complete → ./artex (${APP_VERSION})"

  info "Starting up… (Press Ctrl-C to stop). Default binding is 127.0.0.1:8787; on first access, enter the [auth] setup token from the logs below on the /setup screen"
  ./artex
}

echo "=============================="
echo "  ARTEX Install"
echo "  1) Full Docker install"
echo "  2) Local run (go compile)"
echo "=============================="
case "$(ask 'Select' 1)" in
  1) install_docker ;;
  2) install_local ;;
  *) die "Invalid selection" ;;
esac
