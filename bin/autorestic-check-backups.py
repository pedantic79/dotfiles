#!/usr/bin/env python3
"""Check that every autorestic location has a snapshot from the last 24 hours.

autorestic-backup.sh runs this after each nightly backup. It writes what is wrong to
~/.local/state/backups/problems, one line each, where `bin/fleet status` on the
Mac reads it; an empty file means the backups are working. It also prints the
problems, so cron mails them.
"""

import json
import re
import socket
import subprocess
from datetime import datetime, timedelta, timezone
from pathlib import Path

HOME = Path.home()
CONFIG = HOME / ".autorestic.yml"
PROBLEMS = HOME / ".local/state/backups/problems"
MAX_AGE = timedelta(hours=24)


def locations() -> list[str]:
    """Read the location names, the keys under `locations:`, without a YAML parser."""
    names, inside = [], False
    for line in CONFIG.read_text().splitlines():
        if line.strip() and not line.startswith((" ", "#")):
            inside = line.startswith("locations:")
        elif inside and (match := re.fullmatch(r"  ([\w.-]+):\s*", line)):
            names.append(match[1])
    return names


def latest_snapshots() -> dict[str, datetime]:
    """Return when each location's newest snapshot from this host was taken."""
    # autorestic prints nothing without -v, and with it, headers before restic's JSON.
    command = [
        str(HOME / "bin/autorestic"), "-v", "-c", str(CONFIG), "exec", "-b", "remote", "--",
        "snapshots", "--no-lock", "--json", "--latest", "1", "--group-by", "host,tags",
        "--host", socket.gethostname(),
    ]
    result = subprocess.run(command, capture_output=True, text=True, timeout=300)
    groups = json.loads(next(line for line in result.stdout.splitlines() if line.startswith("[")))

    latest: dict[str, datetime] = {}
    for group in groups or []:
        for snapshot in group["snapshots"]:
            # restic writes nanoseconds; seconds are precise enough.
            taken = datetime.fromisoformat(re.sub(r"\.\d+", "", snapshot["time"]))
            for tag in snapshot.get("tags") or []:
                if tag.startswith("ar:location:"):
                    name = tag.removeprefix("ar:location:")
                    latest[name] = max(latest.get(name, taken), taken)
    return latest


def find_problems() -> list[str]:
    try:
        latest = latest_snapshots()
    except (subprocess.TimeoutExpired, StopIteration, ValueError):
        return ["cannot list snapshots"]

    now = datetime.now(timezone.utc)
    problems = []
    for name in locations():
        if name not in latest:
            problems.append(f"{name}: no snapshot")
        elif now - latest[name] > MAX_AGE:
            hours = (now - latest[name]) // timedelta(hours=1)
            problems.append(f"{name}: last snapshot {hours} hours ago")
    return problems


def main() -> None:
    problems = find_problems()

    PROBLEMS.parent.mkdir(parents=True, exist_ok=True)
    temporary = PROBLEMS.with_suffix(".tmp")
    temporary.write_text("".join(f"{problem}\n" for problem in problems))
    temporary.replace(PROBLEMS)

    for problem in problems:
        print(f"backup check: {problem}")


if __name__ == "__main__":
    main()
