#!/usr/bin/env bash
# Database steps of the production cutover. Runs INSIDE the SQL Server container, which is the only
# place that can reach the database — nothing publishes 1433. See deploy/README.md for the order.
#
# deploy.sh puts this directory on the host; copy it into TTV_BACKUPS_PATH, which is mounted at
# /var/opt/mssql/backups, then:
#
#   docker exec ttv-sqlserver-prod bash /var/opt/mssql/backups/cutover/cutover.sh <command>
#
# Driving it through a script rather than inline sqlcmd keeps the SA password, and three layers of
# PowerShell/docker/bash quoting, off the command line.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DB="${TTV_DB:-TTV}"
[[ "$DB" =~ ^[A-Za-z0-9_]+$ ]] || { echo "invalid database name: $DB" >&2; exit 1; }
export SQLCMDPASSWORD="${MSSQL_SA_PASSWORD:?MSSQL_SA_PASSWORD is not set in this container}"

# -b: exit non-zero on a SQL error. -I: QUOTED_IDENTIFIER ON, which filtered indexes require.
sql() { /opt/mssql-tools18/bin/sqlcmd -S localhost -U sa -C -b -I "$@"; }

usage() {
    cat <<'EOF'
cutover.sh restore <file.bak>   restore a backup from the backups directory over the TTV database
cutover.sh migrate              bring the schema up to date (idempotent, no seeding)
cutover.sh reset-keys           delete Duende signing keys and persisted grants; signs everyone out
cutover.sh counts               row count per table, to compare against the source database
cutover.sh media-paths          list the media files the database refers to, for check-media.sh
EOF
}

case "${1:-}" in
    restore)
        bak="/var/opt/mssql/backups/$(basename "${2:?restore needs a .bak file name}")"
        [[ -r "$bak" ]] || { echo "cannot read $bak" >&2; exit 1; }
        # The logical names come from the backup: they are whatever the source database was created
        # with, and WITH MOVE needs them exactly.
        moves=""; n=0
        while IFS='|' read -r logical _ type _; do
            case "$type" in
                D) ext=mdf ;;
                L) ext=ldf ;;
                *) continue ;;
            esac
            moves+=", MOVE N'${logical//\'/\'\'}' TO N'/var/opt/mssql/data/${DB}_${n}.${ext}'"
            n=$((n + 1))
        done < <(sql -h -1 -W -s '|' -Q "SET NOCOUNT ON; RESTORE FILELISTONLY FROM DISK = N'${bak}'")
        [[ $n -ge 2 ]] || { echo "could not read the file list from $bak" >&2; exit 1; }
        sql -Q "IF DB_ID(N'${DB}') IS NOT NULL ALTER DATABASE [${DB}] SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
                RESTORE DATABASE [${DB}] FROM DISK = N'${bak}' WITH REPLACE${moves};
                ALTER DATABASE [${DB}] SET MULTI_USER;"
        ;;
    migrate)
        sql -d "$DB" -i "$HERE/migrate.sql"
        sql -d "$DB" -W -Q "SET NOCOUNT ON; SELECT MigrationId FROM __EFMigrationsHistory ORDER BY MigrationId"
        ;;
    reset-keys)
        sql -d "$DB" -i "$HERE/reset-keys.sql"
        ;;
    counts)
        sql -d "$DB" -W -s '|' -i "$HERE/row-counts.sql"
        ;;
    media-paths)
        # Written here rather than redirected on the host: PowerShell 5.1 would save it as UTF-16.
        out=/var/opt/mssql/backups/media-paths.txt
        sql -d "$DB" -h -1 -W -w 4000 -f o:65001 -i "$HERE/media-paths.sql" -o "$out"
        echo "wrote $out ($(wc -l < "$out") files)"
        ;;
    *) usage; exit 1 ;;
esac
