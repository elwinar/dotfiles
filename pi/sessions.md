# Session index (sessions.sqlite)

Recall layer for pi sessions. The raw JSONL transcripts under `sessions/` are
the lossless source of truth and are never pruned; `sessions.sqlite` is a
derived FTS5 search index over them. `memory.md` is the always-injected cache
of user-fit guidelines; this index is for *episodic* recall — what was
discussed, decided, or done in which past session, worktree, and date.

## Maintenance

- `python3 ~/.pi/agent/index-sessions.py` — incremental, idempotent, safe to
  run while a session is active (an active session's file is just re-indexed).
- `python3 ~/.pi/agent/index-sessions.py --rebuild` — reindex everything.
- The daily pi-learn review runs the incremental index automatically. Run it
  yourself before searching for *today's* sessions (the daily index lags by
  up to one day).

## Schema

- `sessions`: `id, path, cwd, started, ended, user_turns, first_user_text`.
  One row per transcript; `cwd` + `started` + `first_user_text` are the scent
  for finding the right session without searching turns.
- `turns_fts` (FTS5): `session_id, seq, ts, role, text`. User and assistant
  text only — no tool results or thinking (read the JSONL for those).
  `seq` is the 1-based line number of the event in the JSONL.

## Search

CLI: `python3 -m sqlite3 ~/.pi/agent/sessions.sqlite "…SQL…"`
(rows print as Python tuples; to get one clean value, concatenate columns
with `||` in the SQL).

Which sessions discuss something:

```sql
SELECT started, cwd, first_user_text
FROM sessions WHERE id IN (
  SELECT session_id FROM turns_fts WHERE turns_fts MATCH 'golden AND "re-record"'
);
```

Ranked snippets (text is FTS column 4; filter roles with `AND t.role='user'`):

```sql
SELECT s.cwd, t.ts, t.seq, snippet(turns_fts, 4, '[[', ']]', '…', 15)
FROM turns_fts t JOIN sessions s ON s.id = t.session_id
WHERE turns_fts MATCH '"backup schedule"' ORDER BY rank LIMIT 10;
```

Match syntax: `a AND b`, `a OR b`, `prefix*`; multi-word and hyphenated
terms must be double-quoted (`"re-record"` — unquoted, FTS5 misparses it).

Read a hit verbatim (`seq` is the line number in the JSONL at `s.path`):

```sql
SELECT s.path || '|' || t.seq FROM turns_fts t
JOIN sessions s ON s.id = t.session_id
WHERE turns_fts MATCH 'thermonuclear' AND t.role = 'user' LIMIT 1;
-- ('/…/xxx.jsonl|42',)
```

```sh
row=$(printf '%s' "$out" | tr -d "'(\),")
sed -n "${row#*|}p" "${row%|*}" | jq -c '{ts, role: .message.role,
  text: [.message.content[]? | select(.type=="text") | .text]}'
```

## Rules

- The index is disposable: if it is missing or corrupt, delete the file and
  run `--rebuild` (a few minutes over the full archive).
- Never edit the database by hand; re-derive it from the transcripts.
