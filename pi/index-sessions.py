#!/usr/bin/env python3
"""Incrementally index pi session transcripts into sessions.sqlite (FTS5).

The raw JSONL files under sessions/ are the source of truth; this is a
derived search index. Idempotent, safe to run at any time (an active
session's file is simply re-indexed). See sessions.md for schema and
search examples.

Usage: index-sessions.py [--rebuild]
"""
import json
import sqlite3
import sys
from pathlib import Path

AGENT = Path(__file__).resolve().parent
DB = AGENT / "sessions.sqlite"
SESSIONS = AGENT / "sessions"

SCHEMA = """
CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT);
CREATE TABLE IF NOT EXISTS sessions(
  id TEXT PRIMARY KEY,
  path TEXT NOT NULL UNIQUE,
  cwd TEXT,
  started TEXT,
  ended TEXT,
  user_turns INTEGER,
  first_user_text TEXT
);
CREATE VIRTUAL TABLE IF NOT EXISTS turns_fts USING fts5(
  session_id UNINDEXED,
  seq UNINDEXED,
  ts UNINDEXED,
  role,
  text
);
CREATE TABLE IF NOT EXISTS indexed(path TEXT PRIMARY KEY, mtime REAL);
"""


def text_of(content):
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return "\n".join(
            b.get("text", "")
            for b in content
            if isinstance(b, dict) and b.get("type") == "text" and b.get("text")
        )
    return ""


def index_file(con, path):
    """Parse one transcript; upsert its sessions row and turns_fts rows.

    Returns (session_id, n_turns_rows) or None if no session header found.
    """
    sid, cwd, started, ended = None, None, None, None
    user_turns, first_user = 0, None
    rows = []
    with path.open() as f:
        for seq, line in enumerate(f, 1):
            try:
                ev = json.loads(line)
            except ValueError:
                continue
            if ev.get("type") == "session":
                sid, cwd = ev.get("id"), ev.get("cwd")
                started = ev.get("timestamp")
            elif ev.get("type") == "message":
                msg = ev.get("message") or {}
                role = msg.get("role")
                if role not in ("user", "assistant"):
                    continue
                ts = ev.get("timestamp")
                if ts:
                    ended = ts
                text = text_of(msg.get("content")).strip()
                if not text:
                    continue
                rows.append((sid, seq, ts, role, text))
                if role == "user":
                    user_turns += 1
                    if first_user is None:
                        first_user = text[:300]
    if sid is None:
        return None
    with con:
        con.execute("DELETE FROM turns_fts WHERE session_id = ?", (sid,))
        con.executemany("INSERT INTO turns_fts VALUES (?,?,?,?,?)", rows)
        con.execute(
            """INSERT INTO sessions(id,path,cwd,started,ended,user_turns,first_user_text)
               VALUES (?,?,?,?,?,?,?)
               ON CONFLICT(id) DO UPDATE SET
                 path=excluded.path, cwd=excluded.cwd, started=excluded.started,
                 ended=excluded.ended, user_turns=excluded.user_turns,
                 first_user_text=excluded.first_user_text""",
            (sid, str(path), cwd, started, ended, user_turns, first_user),
        )
    return sid, len(rows)


def main():
    rebuild = "--rebuild" in sys.argv
    if not SESSIONS.is_dir():
        print(f"no sessions dir at {SESSIONS}", file=sys.stderr)
        return 1
    con = sqlite3.connect(DB)
    con.execute("PRAGMA journal_mode=WAL")
    con.executescript(SCHEMA)
    if rebuild:
        con.executescript(
            "DELETE FROM sessions; DELETE FROM turns_fts; DELETE FROM indexed;"
        )

    current = {str(p): p.stat().st_mtime for p in SESSIONS.rglob("*.jsonl")}
    done = dict(con.execute("SELECT path, mtime FROM indexed"))

    stale = [p for p in done if p not in current]
    if stale:
        ids = [r[0] for r in con.execute(
            "SELECT id FROM sessions WHERE path IN (%s)" % ",".join("?" * len(stale)),
            stale,
        )]
        with con:
            con.executemany("DELETE FROM turns_fts WHERE session_id = ?",
                            [(i,) for i in ids])
            con.executemany("DELETE FROM sessions WHERE path = ?", [(p,) for p in stale])
            con.executemany("DELETE FROM indexed WHERE path = ?", [(p,) for p in stale])

    added = updated = skipped = failed = 0
    for spath, mtime in sorted(current.items()):
        path = Path(spath)
        prev = done.get(spath)
        if prev == mtime:
            skipped += 1
            continue
        try:
            res = index_file(con, path)
        except Exception as e:  # keep going; report at the end
            failed += 1
            print(f"failed: {path}: {e}", file=sys.stderr)
            continue
        if res is None:
            print(f"skipped (no session header): {path}", file=sys.stderr)
            continue
        with con:
            con.execute(
                "INSERT INTO indexed(path, mtime) VALUES (?,?) "
                "ON CONFLICT(path) DO UPDATE SET mtime=excluded.mtime",
                (str(path), mtime),
            )
        if prev is None:
            added += 1
        else:
            updated += 1

    nsess = con.execute("SELECT COUNT(*) FROM sessions").fetchone()[0]
    nturns = con.execute("SELECT COUNT(*) FROM turns_fts").fetchone()[0]
    print(f"sessions: {nsess} / turns indexed: {nturns} "
          f"(+{added} new, ~{updated} updated, ={skipped} unchanged, {failed} failed)")
    return 0 if failed == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
