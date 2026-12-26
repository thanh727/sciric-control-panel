"""Read minimized response usage from the selected CRO Observe registry."""

from contextlib import closing
from datetime import datetime, timedelta
import json
import os
from pathlib import Path
import re
import sqlite3
import stat
import sys
from zoneinfo import ZoneInfo


ZONE = ZoneInfo("Asia/Saigon")
FILTER = re.compile(r"[a-f0-9]{16,64}\Z")
COUNTERS = ("input_tokens", "cached_input_tokens", "output_tokens", "reasoning_output_tokens")
FIELDS = ("uncached_input_tokens", "cached_input_tokens", "output_tokens", "reasoning_output_tokens")


def read_database(folder):
    directory = folder.lstat()
    if not stat.S_ISDIR(directory.st_mode) or directory.st_uid != os.getuid() or directory.st_mode & 0o077:
        raise ValueError("CRO Observe state is not private")
    path = folder / "observe.sqlite3"
    info = path.lstat()
    if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077 or info.st_nlink != 1:
        raise ValueError("CRO Observe registry is not private")
    return sqlite3.connect(path.as_uri() + "?mode=ro", uri=True, timeout=2)


def report(db, days, project="", session="", now=None):
    if days not in (1, 7, 30) or any(value and not FILTER.fullmatch(value) for value in (project, session)):
        raise ValueError("invalid CRO usage selection")
    today = (now or datetime.now(ZONE)).astimezone(ZONE).date()
    scope = (str(today - timedelta(days=days - 1)), str(today), project, project, session, session)
    condition = """day BETWEEN ? AND ? AND (? = '' OR project = ?) AND (? = '' OR session = ?)"""
    projection = ", ".join(
        "CASE WHEN json_type(data, '$.%s') = 'integer' AND "
        "json_extract(data, '$.%s') BETWEEN 0 AND 1000000000 "
        "THEN json_extract(data, '$.%s') END AS %s" % (field, field, field, field)
        for field in COUNTERS
    )
    responses = f"""
        WITH source AS (
            SELECT identity, at, project, session, json_extract(data, '$.model') AS model,
                   json_extract(data, '$.outcome') AS outcome, {projection}
            FROM events WHERE {condition} AND kind = 'response'
            AND json_extract(data, '$.metric_basis') = 'per_response'
        ), usage AS (
            SELECT identity, at, project, session, model, outcome,
                   CASE WHEN cached_input_tokens <= input_tokens
                        THEN input_tokens - cached_input_tokens END AS uncached_input_tokens,
                   CASE WHEN input_tokens IS NULL OR cached_input_tokens <= input_tokens
                        THEN cached_input_tokens END AS cached_input_tokens,
                   output_tokens, CASE WHEN output_tokens IS NULL OR reasoning_output_tokens <= output_tokens
                                      THEN reasoning_output_tokens END AS reasoning_output_tokens
            FROM source
        )
    """
    sums = ", ".join(f"SUM({field}), COUNT({field})" for field in FIELDS)
    db.row_factory = sqlite3.Row
    count, last, *aggregates = db.execute(
        responses + f"SELECT COUNT(*), MAX(at), {sums} FROM usage", scope
    ).fetchone()
    snapshots = db.execute(f"SELECT COUNT(*) FROM events WHERE {condition} AND kind='cumulative_presence'", scope).fetchone()[0]
    rows = db.execute(
        responses + "SELECT * FROM usage ORDER BY at DESC, identity DESC LIMIT 40", scope
    ).fetchall()
    return {
        "response_count": count,
        "snapshot_count": snapshots,
        "last_observed": last,
        "metrics": {
            field: {"known": aggregates[index * 2], "measured": aggregates[index * 2 + 1]}
            for index, field in enumerate(FIELDS)
        },
        "recent": [dict(row) for row in rows],
    }


def main():
    folder, days, project, session = sys.argv[1:]
    with closing(read_database(Path(folder))) as db:
        db.execute("PRAGMA query_only=ON")
        db.execute("BEGIN")
        print(json.dumps(report(db, int(days), project, session), allow_nan=False))


if __name__ == "__main__":
    main()
