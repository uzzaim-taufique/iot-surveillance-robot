#!/usr/bin/env bash
# Install and prepare PostgreSQL plus the analytics API inside WSL.
#
#   bash scripts/setup_database.sh            # create the database and API venv
#   bash scripts/setup_database.sh --apt      # also apt-install PostgreSQL (uses sudo)
#   bash scripts/setup_database.sh --seed-demo  # add labelled demo rows for the dashboard
#
# Settings (environment): SURVEILLANCE_DB_USER, SURVEILLANCE_DB_PASSWORD,
# SURVEILLANCE_DB_NAME. The URL is written to ~/.config/surveillance/db.env,
# which the API start script reads. The defaults are for local development only.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DB_USER="${SURVEILLANCE_DB_USER:-surveillance}"
DB_PASSWORD="${SURVEILLANCE_DB_PASSWORD:-surveillance}"
DB_NAME="${SURVEILLANCE_DB_NAME:-surveillance}"
APT=0
SEED=()
for argument in "$@"; do
  case "$argument" in
    --apt) APT=1 ;;
    --seed-demo) SEED=(--seed-demo) ;;
    *) echo "Unknown option: $argument" >&2; exit 2 ;;
  esac
done

step() { printf '\n==> %s\n' "$*"; }

for value in "$DB_USER" "$DB_PASSWORD" "$DB_NAME"; do
  # Keeps the connection URL valid without percent-encoding.
  if [[ ! $value =~ ^[A-Za-z0-9._-]+$ ]]; then
    echo "Database user, password and name may only use letters, digits, '.', '_' and '-'." >&2
    exit 2
  fi
done

if [[ $APT -eq 1 ]]; then
  step "Installing PostgreSQL"
  sudo apt-get update
  sudo apt-get install -y postgresql python3-psycopg2 python3-venv
fi

if ! command -v psql >/dev/null; then
  echo "PostgreSQL is not installed. Rerun with --apt." >&2
  exit 1
fi

step "Starting PostgreSQL"
if ! pg_isready -q -h 127.0.0.1 -p 5432; then
  # WSL often runs without systemd; the service command works either way.
  sudo service postgresql start
  for _ in $(seq 1 20); do
    pg_isready -q -h 127.0.0.1 -p 5432 && break
    sleep 0.5
  done
fi
pg_isready -h 127.0.0.1 -p 5432

step "Creating role $DB_USER and database $DB_NAME"
sudo -u postgres psql -v ON_ERROR_STOP=1 -q \
  -v user="$DB_USER" -v pass="$DB_PASSWORD" -v db="$DB_NAME" <<'SQL'
SELECT format('CREATE ROLE %I LOGIN PASSWORD %L', :'user', :'pass')
WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = :'user') \gexec
SELECT format('ALTER ROLE %I LOGIN PASSWORD %L', :'user', :'pass') \gexec
SELECT format('CREATE DATABASE %I OWNER %I', :'db', :'user')
WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = :'db') \gexec
SQL

DB_URL="postgresql://$DB_USER:$DB_PASSWORD@127.0.0.1:5432/$DB_NAME"
mkdir -p "$HOME/.config/surveillance"
umask 077
printf 'SURVEILLANCE_DB_URL=%s\n' "$DB_URL" > "$HOME/.config/surveillance/db.env"
umask 022
echo "Wrote $HOME/.config/surveillance/db.env"

step "Creating the analytics API environment"
if [[ ! -x $REPO/.venv_backend/bin/python ]]; then
  python3 -m venv "$REPO/.venv_backend"
fi
"$REPO/.venv_backend/bin/pip" install --upgrade pip -q
"$REPO/.venv_backend/bin/pip" install -q -r "$REPO/backend/requirements.txt"

step "Applying the schema"
SURVEILLANCE_DB_URL="$DB_URL" "$REPO/.venv_backend/bin/python" "$REPO/setup_local_db.py" "${SEED[@]}"

if [[ $DB_URL != "postgresql://surveillance:surveillance@127.0.0.1:5432/surveillance" ]]; then
  # The ROS logger reads SURVEILLANCE_DB_URL; login shells started by the app load ~/.profile.
  if ! grep -q 'surveillance/db.env' "$HOME/.profile" 2>/dev/null; then
    printf '\n# Surveillance activity database\nset -a; [ -f "$HOME/.config/surveillance/db.env" ] && . "$HOME/.config/surveillance/db.env"; set +a\n' >> "$HOME/.profile"
    echo "Added the database URL to ~/.profile for the ROS logger."
  fi
fi

step "Done"
echo "Start the API with: bash scripts/run_api.sh"
