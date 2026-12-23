#!/usr/bin/python3
import subprocess
from pathlib import Path


def postgres(*args, **kwargs):
    return subprocess.run(
        ["runuser", "-u", "postgres", "--", *args], check=True, text=True, **kwargs
    )


def main():
    subprocess.run(["mountpoint", "-q", "/var/lib/postgresql"], check=True)
    for path in (
        "/etc/foodorder-backup/conf.d/credentials.conf",
        "/var/lib/postgresql/.pgpass",
        "/var/lib/postgresql/.config/rclone/rclone.conf",
    ):
        if not Path(path).stat().st_size:
            raise SystemExit(f"Пустой файл учетных данных: {path}")

    subprocess.run([
        "curl", "-fsS", "https://storage.yandexcloud.net/cloud-certs/CA.pem",
        "-o", "/etc/foodorder-backup/yandex-ca.pem",
    ], check=True)
    Path("/etc/postgresql/17/main/conf.d/backup.conf").write_text(
        """archive_mode = on
archive_command = 'pgbackrest --config=/etc/foodorder-backup/pgbackrest.conf --config-include-path=/etc/foodorder-backup/conf.d --stanza=foodorder archive-push %p'
archive_timeout = 60s
max_logical_replication_workers = 24
max_worker_processes = 40
max_replication_slots = 32
shared_buffers = 32GB
""", encoding="utf-8"
    )
    subprocess.run(["systemctl", "restart", "postgresql@17-main"], check=True)
    postgres(
        "pgbackrest", "--config=/etc/foodorder-backup/pgbackrest.conf",
        "--config-include-path=/etc/foodorder-backup/conf.d",
        "--stanza=foodorder", "stanza-create",
    )

    for line in Path("/etc/foodorder-backup/sources").read_text().splitlines():
        database, host = line.split()
        source_conn = (
            f"host={host} port=6432 dbname={database} sslmode=verify-full "
            "sslrootcert=/etc/foodorder-backup/yandex-ca.pem"
        )
        owner_conn = f"{source_conn} user={database}"
        subscriber_conn = f"{source_conn} user=backup passfile=/var/lib/postgresql/.pgpass"

        # В tracking сохраняются только метаданные и идентификаторы событий.
        postgres("psql", owner_conn, "-v", "ON_ERROR_STOP=1", input=r"""
SELECT 'CREATE PUBLICATION foodorder_backup'
WHERE NOT EXISTS (SELECT FROM pg_publication WHERE pubname = 'foodorder_backup') \gexec
SELECT format('ALTER PUBLICATION foodorder_backup SET TABLE %s',
              string_agg(format('%I.%I', schemaname, tablename), ', '))
FROM pg_tables
WHERE schemaname = 'public' AND tablename <> 'courier_positions' \gexec
""")
        postgres("psql", "-v", "ON_ERROR_STOP=1", "-v", f"database={database}", input=r"""
SELECT format('CREATE ROLE %I NOLOGIN', :'database')
WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = :'database') \gexec
SELECT format('CREATE DATABASE %I OWNER %I', :'database', :'database')
WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = :'database') \gexec
""")

        tables = postgres(
            "psql", database, "-Atqc", "SELECT count(*) FROM pg_tables WHERE schemaname = 'public'",
            stdout=subprocess.PIPE,
        ).stdout.strip()
        if tables == "0":
            schema = postgres(
                "pg_dump", owner_conn, "--schema=public", "--schema-only",
                "--no-owner", "--no-acl", "--no-publications", "--no-subscriptions",
                stdout=subprocess.PIPE,
            ).stdout
            postgres(
                "psql", database, "-1", "-v", "ON_ERROR_STOP=1",
                "-c", f'SET ROLE "{database}"', "-c", "DROP SCHEMA public", "-f", "-",
                input=schema,
            )

        postgres(
            "psql", database, "-v", "ON_ERROR_STOP=1", "-v", f"connection={subscriber_conn}",
            "-v", f"slot=backup_{database}", input=r"""
SELECT format('CREATE SUBSCRIPTION foodorder_backup CONNECTION %L PUBLICATION foodorder_backup WITH (slot_name = %L, failover = true)', :'connection', :'slot')
WHERE NOT EXISTS (SELECT FROM pg_subscription WHERE subname = 'foodorder_backup'
                  AND subdbid = (SELECT oid FROM pg_database WHERE datname = current_database())) \gexec
"""
        )

    Path("/etc/cron.d/foodorder-backup").write_text(
        """PATH=/usr/local/bin:/usr/bin:/bin
0 2 * * * postgres /usr/local/bin/foodorder-backup-daily
0 0-1,3-23 * * * postgres /usr/local/bin/foodorder-backup-daily incremental
""", encoding="utf-8"
    )


if __name__ == "__main__":
    main()
