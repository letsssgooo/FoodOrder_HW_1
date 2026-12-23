#!/usr/bin/python3
import os
import re
import subprocess
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path


def main():
    photos_bucket = Path("/etc/foodorder-backup/photos.env").read_text().strip().split("=", 1)[1]
    os.environ["RCLONE_CONFIG"] = "/var/lib/postgresql/.config/rclone/rclone.conf"

    for line in Path("/etc/foodorder-backup/sources").read_text().splitlines():
        database, _ = line.split()
        ready = subprocess.run(["psql", database, "-Atqc", """
SELECT count(*) > 0 AND bool_and(srsubstate = 'r')
FROM pg_subscription_rel
WHERE srsubid IN (
    SELECT oid FROM pg_subscription
    WHERE subname = 'foodorder_backup'
    AND subdbid = (SELECT oid FROM pg_database WHERE datname = current_database())
)
"""], check=True, text=True, stdout=subprocess.PIPE).stdout.strip()
        if ready != "t":
            raise SystemExit(f"Начальная синхронизация {database} не завершена")

    incremental = len(sys.argv) > 1 and sys.argv[1] == "incremental"
    backup_type = "incr" if incremental else "full"
    subprocess.run([
        "pgbackrest", "--config=/etc/foodorder-backup/pgbackrest.conf",
        "--config-include-path=/etc/foodorder-backup/conf.d",
        "--stanza=foodorder", f"--type={backup_type}", "backup",
    ], check=True)
    if incremental:
        return

    day = datetime.now(timezone.utc).date()
    cutoff = (day - timedelta(days=30)).isoformat()
    for line in Path("/etc/foodorder-backup/photo-shards").read_text().splitlines():
        bucket, pattern = line.split()
        archive = f"selectel:{bucket}"
        subprocess.run([
            "rclone", "copy", f"yandex:{photos_bucket}", f"{archive}/current",
            "--include", f"/catalog/{pattern}*/**", "--immutable",
            "--transfers", "64", "--tpslimit", "220",
        ], check=True)
        subprocess.run([
            "rclone", "copy", f"{archive}/current", f"{archive}/daily/{day}",
            "--transfers", "64", "--tpslimit", "220",
        ], check=True)

        directories = subprocess.run(
            ["rclone", "lsf", f"{archive}/daily", "--dirs-only"],
            check=True, text=True, stdout=subprocess.PIPE,
        ).stdout.splitlines()
        for directory in directories:
            snapshot = directory.rstrip("/")
            if re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", snapshot) and snapshot < cutoff:
                subprocess.run([
                    "rclone", "purge", f"{archive}/daily/{snapshot}", "--tpslimit", "220",
                ], check=True)


if __name__ == "__main__":
    main()
