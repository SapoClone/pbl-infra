#!/usr/bin/env bash
# Moves the backend to a NEW Neon database and keeps everything else: the role passwords in secrets.tfvars are
# reused (so SSM, ECS and the images do not change), only database_host / database_name change.
#
#   ADMIN_DATABASE_URL='postgresql://owner:pw@ep-xxx.ap-southeast-1.aws.neon.tech/neondb?sslmode=require' \
#     scripts/replace-neon.sh run
#
# Steps (each can be run alone): bootstrap | tfvars | apply | deploy | run (all four, asking before apply/deploy).
# Afterwards the new database is empty: platform's tables come from the deploy's migration task, so seed the first
# platform admin AFTER the deploy with pbl-api/scripts/seed-platform-admin.sh.
# psql comes from the machine, or from a postgres container on Kiri when it is not installed.
set -euo pipefail
cd "$(dirname "$0")/.."
TFVARS=live/prod/secrets.tfvars
: "${ADMIN_DATABASE_URL:?set ADMIN_DATABASE_URL to the new Neon owner connection string (direct host, not -pooler)}"
[[ $ADMIN_DATABASE_URL == *-pooler* ]] && { echo "use the direct host, not the -pooler one (roles/search_path need a session)" >&2; exit 1; }

# host and database name come from the URL
read -r NEW_HOST NEW_DB < <(python3 - "$ADMIN_DATABASE_URL" <<'PY'
import sys, urllib.parse as u
p = u.urlparse(sys.argv[1]); print(p.hostname, p.path.lstrip('/'))
PY
)
pw() { # pw <service>: the service's password from secrets.tfvars
  awk -v s="$1" '$1==s && $2=="=" {gsub(/"/,"",$3); print $3}' "$TFVARS"
}
psql_run() {
  if command -v psql >/dev/null; then psql "$@"; else
    docker --context kiri run --rm -i --network host -v "$PWD/scripts:/scripts:ro" postgres:16-alpine psql "$@"
  fi
}
confirm() { read -r -p "$1 [y/N] " a; [[ $a == y || $a == Y ]]; }

bootstrap() {
  echo "bootstrap: $NEW_HOST / $NEW_DB (roles, schemas, extensions; passwords reused from $TFVARS)"
  local file=scripts/neon-bootstrap.sql
  command -v psql >/dev/null || file=/scripts/neon-bootstrap.sql
  local args=()
  for s in platform catalog customer inventory sales finance integration insight; do
    p=$(pw "$s"); [[ -n $p ]] || { echo "no password for $s in $TFVARS" >&2; exit 1; }
    args+=(-v "${s}_pw=$p")
  done
  psql_run "$ADMIN_DATABASE_URL" -v ON_ERROR_STOP=1 "${args[@]}" -f "$file"
}
tfvars() {
  cp "$TFVARS" "$TFVARS.bak-$(date +%Y%m%d%H%M%S)"
  sed -i -E "s|^(database_host[[:space:]]*=).*|\1 \"$NEW_HOST\"|; s|^(database_name[[:space:]]*=).*|\1 \"$NEW_DB\"|" "$TFVARS"
  echo "tfvars: database_host=$NEW_HOST database_name=$NEW_DB (backup kept next to the file)"
}
apply() { (cd live/prod && terragrunt apply); }
deploy() { # re-runs platform's migration task and rolls every service so they pick up the new host
  gh workflow run deploy.yml --repo SapoClone/pbl-api --ref main
  echo "deploy started: gh run watch --repo SapoClone/pbl-api"
}

case "${1:-}" in
  bootstrap) bootstrap ;;
  tfvars) tfvars ;;
  apply) apply ;;
  deploy) deploy ;;
  run)
    bootstrap; tfvars
    confirm "terragrunt apply now (updates SSM + ECS task env)?" && apply
    confirm "dispatch deploy.yml on pbl-api main?" && deploy
    echo "next: pbl-api/scripts/seed-platform-admin.sh once the deploy's migration task has succeeded"
    ;;
  *) echo "usage: ADMIN_DATABASE_URL=... $0 bootstrap|tfvars|apply|deploy|run" >&2; exit 2 ;;
esac
