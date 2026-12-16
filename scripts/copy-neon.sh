#!/usr/bin/env bash
# Copies every service schema (tables, data, sequences, indexes, RLS policies) from one Neon database to another.
#
#   SOURCE_DATABASE_URL='postgresql://owner:pw@ep-old.../neondb?sslmode=require' \
#   TARGET_DATABASE_URL='postgresql://owner:pw@ep-new.../neondb?sslmode=require' \
#     scripts/copy-neon.sh check | copy | verify | all
#
# Both URLs are the database OWNER's, direct host (not -pooler). The owner bypasses row-level security (the per-service
# roles do not, so they could not read their own tables), which is why the owner copies.
#
# The TARGET must be bootstrapped first (scripts/replace-neon.sh bootstrap, i.e. scripts/neon-bootstrap.sql: roles,
# schemas, extensions) and its service schemas must be empty. Each schema is dumped from the source without owners or
# grants and loaded into the target as that service's role (SET ROLE pbl_<service>), so the objects end up owned by the
# role that owns them in production. Data goes in before the RLS policies are switched on (pg_dump orders it so).
#
# For a consistent copy stop the writers first (scale the ECS services to 0, or pick a quiet moment): each schema is a
# separate snapshot. The dumps are plain SQL files under $DUMP_DIR (default: a fresh temp dir, deleted on success unless
# KEEP_DUMP=1); they contain every row of the database, so treat them like the database itself.
#
# psql / pg_dump run from the postgres:18-alpine image (the client must be at least the server's major version):
# DOCKER_CONTEXT (default "default": Kiri's builder cannot resolve DNS, and the container uses --network host).
# PLATFORM_SCHEMA (default "public"): the schema platform's tables live in (public on Neon; only a local test differs).
set -euo pipefail

: "${SOURCE_DATABASE_URL:?set SOURCE_DATABASE_URL (the current Neon database, owner, direct host)}"
: "${TARGET_DATABASE_URL:?set TARGET_DATABASE_URL (the new Neon database, owner, direct host)}"
for u in "$SOURCE_DATABASE_URL" "$TARGET_DATABASE_URL"; do
  [[ $u == *-pooler* ]] && { echo "use the direct host, not the -pooler one" >&2; exit 1; }
done
[[ $SOURCE_DATABASE_URL != "$TARGET_DATABASE_URL" ]] || { echo "source and target are the same database" >&2; exit 1; }

# libpq tries the next address after 10 s instead of waiting on one that does not answer (a stalled connect hung before)
SOURCE_DATABASE_URL="$SOURCE_DATABASE_URL&connect_timeout=10"
TARGET_DATABASE_URL="$TARGET_DATABASE_URL&connect_timeout=10"

PLATFORM_SCHEMA=${PLATFORM_SCHEMA:-public}
SCHEMAS=("$PLATFORM_SCHEMA" catalog customer inventory sales finance integration insight)
# ONLY_SCHEMAS="public": redo just those (e.g. after a failed one); verify without it compares everything
[[ -z ${ONLY_SCHEMAS:-} ]] || read -r -a SCHEMAS <<<"$ONLY_SCHEMAS"
role_of() { if [[ $1 == "$PLATFORM_SCHEMA" ]]; then echo pbl_platform; else echo "pbl_$1"; fi; }

DUMP_DIR=${DUMP_DIR:-$(mktemp -d)}
chmod 700 "$DUMP_DIR"
IMAGE=postgres:18-alpine
pg() { # pg <command> args...: runs a postgres client tool in a container next to the host network
  docker --context "${DOCKER_CONTEXT:-default}" run --rm -i --network host -v "$DUMP_DIR:/dump" "$IMAGE" "$@"
}
q() { # q <url> <sql>: small queries; a Neon connection now and then stalls, so each attempt has a timeout and is retried
  local i out
  for i in 1 2 3 4; do
    if out=$(timeout -s KILL 60 docker --context "${DOCKER_CONTEXT:-default}" run --rm -i --network host "$IMAGE" \
      psql "$1" -v ON_ERROR_STOP=1 -X -At -c "$2" </dev/null); then printf '%s\n' "$out"; return 0; fi
    echo "  (query attempt $i failed or timed out, retrying)" >&2
  done
  return 1
}

check() {
  local v # plain assignments, so a failed connection stops the script (errexit ignores failures inside echo "$(...)")
  v=$(q "$SOURCE_DATABASE_URL" 'select version()') && echo "source: ${v:0:60}"
  v=$(q "$TARGET_DATABASE_URL" 'select version()') && echo "target: ${v:0:60}"
  for s in "${SCHEMAS[@]}"; do
    local r src tgt has
    r=$(role_of "$s")
    src=$(q "$SOURCE_DATABASE_URL" "select count(*) from pg_tables where schemaname='$s'")
    tgt=$(q "$TARGET_DATABASE_URL" "select count(*) from pg_tables where schemaname='$s'")
    has=$(q "$TARGET_DATABASE_URL" "select count(*) from pg_roles where rolname='$r'")
    [[ $has == 1 ]] || { echo "target has no role $r: run scripts/replace-neon.sh bootstrap first" >&2; exit 1; }
    has=$(q "$TARGET_DATABASE_URL" "select count(*) from pg_namespace where nspname='$s'")
    [[ $has == 1 ]] || { echo "target has no schema $s: run scripts/replace-neon.sh bootstrap first" >&2; exit 1; }
    [[ $tgt == 0 ]] || { echo "target schema $s already has $tgt tables: the target must be empty" >&2; exit 1; }
    printf '  %-12s source %3s tables, target empty, role %s ok\n' "$s" "$src" "$r"
  done
  echo "check: ok"
}

copy() {
  for s in "${SCHEMAS[@]}"; do
    local r
    r=$(role_of "$s")
    echo "copy: $s -> role $r"
    pg pg_dump "$SOURCE_DATABASE_URL" --schema="$s" --no-owner --no-privileges --format=plain --file="/dump/$s.sql" || return 1
    # the schema exists already (bootstrap created it with its owner)
    # (and its comment: only the schema's owner may set it, and the target's is the same already)
    sed -i -E "/^CREATE SCHEMA $s;\$/d; /^COMMENT ON SCHEMA $s IS /d" "$DUMP_DIR/$s.sql"
    { echo "SET ROLE $r;"; cat "$DUMP_DIR/$s.sql"; } |
      pg psql "$TARGET_DATABASE_URL" -v ON_ERROR_STOP=1 -X -q --single-transaction -f - >/dev/null || { echo "copy of $s failed" >&2; return 1; }
  done
  echo "copy: done"
}

counts_sql() { # one UNION query with the exact row count of every table of the schemas, ordered
  local s lists=""
  for s in "${SCHEMAS[@]}"; do lists+="'$s',"; done
  q "$1" "select string_agg(format('select %L as t, count(*) as n from %I.%I', schemaname||'.'||tablename, schemaname, tablename), ' union all ' order by schemaname, tablename) from pg_tables where schemaname in (${lists%,})"
}
verify() {
  local sql_src sql_tgt bad=0
  sql_src="$(counts_sql "$SOURCE_DATABASE_URL")"
  sql_tgt="$(counts_sql "$TARGET_DATABASE_URL")"
  # sorted here, not by the servers: two databases can collate differently
  pg psql "$SOURCE_DATABASE_URL" -X -At -F ' ' -c "$sql_src" | LC_ALL=C sort >"$DUMP_DIR/counts.source"
  pg psql "$TARGET_DATABASE_URL" -X -At -F ' ' -c "$sql_tgt" | LC_ALL=C sort >"$DUMP_DIR/counts.target"
  if diff -u "$DUMP_DIR/counts.source" "$DUMP_DIR/counts.target"; then
    echo "verify: $(wc -l <"$DUMP_DIR/counts.source") tables, every row count identical; $(awk '{s+=$2} END{print s}' "$DUMP_DIR/counts.source") rows in total"
  else
    bad=1
    echo "verify: row counts differ (see the diff above)" >&2
  fi
  return $bad
}

cleanup() { [[ ${KEEP_DUMP:-0} == 1 ]] && echo "dumps kept in $DUMP_DIR" || rm -rf "$DUMP_DIR"; }
trap cleanup EXIT

case "${1:-}" in
  check) check ;;
  copy) check && copy ;;
  verify) verify ;;
  all) check && copy && verify ;;
  *) echo "usage: SOURCE_DATABASE_URL=... TARGET_DATABASE_URL=... $0 check|copy|verify|all" >&2; exit 2 ;;
esac
