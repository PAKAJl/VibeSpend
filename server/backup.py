#!/usr/bin/env python3
"""Back up the VibeSpend SQLite database, keeping the newest N copies.

Usage: backup.py <source.db> <backup-dir> <keep>
"""
import os
import sqlite3
import sys
import time


def main(argv):
    if len(argv) != 4:
        print("usage: backup.py <source.db> <backup-dir> <keep>", file=sys.stderr)
        return 2
    source_path, backup_dir, keep = argv[1], argv[2], int(argv[3])
    if not os.path.isfile(source_path):
        print("source database not found: %s" % source_path, file=sys.stderr)
        return 1

    os.makedirs(backup_dir, exist_ok=True)
    stamp = time.strftime("%Y%m%d-%H%M%S", time.gmtime())
    destination_path = os.path.join(backup_dir, "vibespend-%s.db" % stamp)
    temporary_path = destination_path + ".tmp"

    source = sqlite3.connect("file:%s?mode=ro" % source_path, uri=True, timeout=10)
    destination = sqlite3.connect(temporary_path)
    try:
        source.backup(destination)
    finally:
        destination.close()
        source.close()
    os.replace(temporary_path, destination_path)

    backups = sorted(
        name
        for name in os.listdir(backup_dir)
        if name.startswith("vibespend-") and name.endswith(".db")
    )
    for old_name in backups[:-keep] if keep > 0 and len(backups) > keep else []:
        os.remove(os.path.join(backup_dir, old_name))

    print("backup: %s" % destination_path)
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
