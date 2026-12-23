#!/usr/bin/env python3
"""Test that the backups can be restored, for every machine in the repository.

Cron runs this monthly on one machine. It reads all the data in the repository, restores
the newest snapshot of each location into a temporary directory, and checks the SQLite
databases and zip files in it. It writes what is wrong to
~/.local/state/backups/restore-problems, one line each, where `bin/fleet status` on the
Mac reads it; an empty file means the test passed. It also prints the problems, with
restic's full errors, so cron mails them.

It calls restic directly, because autorestic allows only one run at a time and could turn
away a nightly backup. It takes no repository lock, for the same reason.
"""

import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import traceback
import zipfile
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone
from pathlib import Path

HOME = Path.home()
ENV_FILE = HOME / ".autorestic.env"
PROBLEMS = HOME / ".local/state/backups/restore-problems"
REPOSITORY = "b2:silent0-backup"
ENV_PREFIX = "AUTORESTIC_REMOTE_"
LOCATION_TAG = "ar:location:"
DATABASE_SUFFIXES = {".db", ".sqlite", ".sqlite3"}

# Locations with no newer snapshot are retired. autorestic-check-backups.py reports
# current ones that stop being backed up, long before they reach this age.
MAX_AGE = timedelta(days=7)
WORKERS = 3


def restic(*arguments: str) -> str:
    """Run restic with autorestic's credentials and return its output."""
    environment = {**os.environ, "RESTIC_REPOSITORY": REPOSITORY}
    for line in ENV_FILE.read_text().splitlines():
        name, separator, value = line.partition("=")
        if separator and name.startswith(ENV_PREFIX):
            environment[name.removeprefix(ENV_PREFIX)] = value

    result = subprocess.run(
        ["restic", "--no-lock", *arguments],
        env=environment, capture_output=True, text=True, timeout=1800,
    )
    if result.returncode != 0:
        print(result.stderr, end="", file=sys.stderr)
        lines = result.stderr.strip().splitlines() or ["no error message"]
        raise RuntimeError(f"restic {arguments[0]} failed: {lines[-1]}")
    return result.stdout


def current_snapshots() -> dict[str, str]:
    """Return the newest snapshot ID of each current location, as `host location`."""
    newest: dict[str, tuple[datetime, str]] = {}
    for snapshot in json.loads(restic("snapshots", "--json")):
        taken = datetime.fromisoformat(snapshot["time"])
        if datetime.now(timezone.utc) - taken > MAX_AGE:
            continue

        for tag in snapshot.get("tags") or []:
            if tag.startswith(LOCATION_TAG):
                name = f"{snapshot['hostname']} {tag.removeprefix(LOCATION_TAG)}"
                newest[name] = max(newest.get(name, (taken, snapshot["id"])), (taken, snapshot["id"]))
    return {name: snapshot_id for name, (_, snapshot_id) in newest.items()}


def file_problem(path: Path) -> str | None:
    """Check a SQLite database or zip file. Other files need only have been restored."""
    try:
        with path.open("rb") as file:
            is_database = file.read(16) == b"SQLite format 3\0"
    except OSError as error:
        return f"cannot read file: {error.strerror}"

    if is_database:
        try:
            connection = sqlite3.connect(f"{path.as_uri()}?mode=ro", uri=True)
            result = connection.execute("PRAGMA integrity_check").fetchone()[0]
            tables = connection.execute("SELECT count(*) FROM sqlite_master").fetchone()[0]
            connection.close()
        except sqlite3.Error as error:
            return str(error)
        if result != "ok":
            # The first line can be only a heading, "*** in database main ***".
            return result.splitlines()[-1]
        return None if tables else "database is empty"

    # An empty or damaged export can lack the header.
    if path.suffix in DATABASE_SUFFIXES:
        return "not a SQLite database"

    if path.suffix == ".zip":
        try:
            with zipfile.ZipFile(path) as archive:
                if not archive.namelist():
                    return "zip is empty"
                damaged = archive.testzip()
        except Exception as error:  # Damage also raises zlib.error, RuntimeError and others.
            return f"cannot read zip: {error}"
        return f"{damaged} is damaged" if damaged else None

    return None


def test_location(name: str, snapshot_id: str) -> list[str]:
    """Restore one snapshot, check its files, and delete them again."""
    with tempfile.TemporaryDirectory(prefix="restore-test-", dir="/var/tmp") as directory:
        try:
            restic("restore", snapshot_id, "--target", directory, "--verify")
        except (RuntimeError, subprocess.TimeoutExpired) as error:
            return [f"{name}: {error}"]

        files = [path for path in Path(directory).rglob("*") if path.is_file() and not path.is_symlink()]
        if not files:
            return [f"{name}: restored no files"]

        return [
            f"{name}: {path.relative_to(directory)}: {problem}"
            for path in files
            if (problem := file_problem(path))
        ]


def test_repository() -> list[str]:
    try:
        restic("check", "--read-data")
    except (RuntimeError, subprocess.TimeoutExpired) as error:
        return [f"repository: {error}"]
    return []


def find_problems() -> list[str]:
    try:
        snapshots = current_snapshots()
    except (RuntimeError, subprocess.TimeoutExpired, ValueError) as error:
        return [f"cannot list snapshots: {error}"]
    if not snapshots:
        return ["no current snapshots to restore"]

    with ThreadPoolExecutor(WORKERS) as pool:
        tests = [pool.submit(test_repository)]
        tests += [pool.submit(test_location, *item) for item in sorted(snapshots.items())]
        return [problem for test in tests for problem in test.result()]


def main() -> None:
    # Record a crash too, or the last run's result would stay in place as if it were new.
    try:
        problems = find_problems()
    except Exception as error:
        traceback.print_exc()
        problems = [f"test crashed: {type(error).__name__}: {error}"]

    PROBLEMS.parent.mkdir(parents=True, exist_ok=True)
    temporary = PROBLEMS.with_suffix(".tmp")
    temporary.write_text("".join(f"{problem}\n" for problem in problems))
    temporary.replace(PROBLEMS)

    for problem in problems:
        print(f"restore test: {problem}")


if __name__ == "__main__":
    main()
