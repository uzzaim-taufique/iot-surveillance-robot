#!/usr/bin/env bash
# Start the analytics API on port 8000 (inside WSL). Windows reaches it at
# http://localhost:8000 through WSL's localhost forwarding.
set -euo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="$HOME/.config/surveillance/db.env"
if [[ -f $ENV_FILE ]]; then
  set -a
  # shellcheck disable=SC1090
  source "$ENV_FILE"
  set +a
fi
if ! pg_isready -q -h 127.0.0.1 -p 5432; then
  sudo service postgresql start
fi
cd "$REPO"
exec "$REPO/.venv_backend/bin/uvicorn" backend.main:app --host 127.0.0.1 --port "${PORT:-8000}"
