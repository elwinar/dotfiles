#!/usr/bin/env bash
# pi-learn review loop (daily via systemd user timer; only while connected).
# Runs a headless pi session that reviews recent user session transcripts and
# evolves ~/.pi/agent/memory.md ("who is the user" guidelines). Every normal
# session reads memory.md at start via AGENTS.md. Never overwrites memory on
# failure/empty output — the watermark is only advanced on a successful run.
# Each run writes a log under ~/.pi/agent/review-logs/ (kept 14) for diagnosis.
set -uo pipefail

AGENT_DIR="$HOME/.pi/agent"
SESSIONS="$AGENT_DIR/sessions"
MEMORY="$AGENT_DIR/memory.md"
WATERMARK="$AGENT_DIR/.review-watermark"
PROMPT_SRC="$AGENT_DIR/review-instructions.md"
PI="$HOME/.local/share/mise/shims/pi"
MODEL="codix/medium"
LOGDIR="$AGENT_DIR/review-logs"
KEEP_LOGS=14

log() { echo "[pi-learn] $*"; }
notify_error() {
  echo "[pi-learn] ERROR: $*" >&2
  # Notification daemon may be missing right after boot; wait (bounded) for it.
  command -v gdbus >/dev/null 2>&1 && gdbus wait --session --timeout 60 org.freedesktop.Notifications || true
  command -v notify-send >/dev/null 2>&1 && notify-send -u critical "pi-learn review failed" "$*" || true
}

# Window: from the last successful review, else first-run default (30 days).
SINCE="$(cat "$WATERMARK" 2>/dev/null || date -d '30 days ago' '+%Y-%m-%d %H:%M')"

readarray -t FILES < <(find "$SESSIONS" -type f -name '*.jsonl' -newermt "$SINCE" -print 2>/dev/null | sort)

# Per-run log: header, pi stderr and full output — makes failures diagnosable.
mkdir -p "$LOGDIR"
RUNLOG="$LOGDIR/$(date '+%Y%m%d-%H%M').log"
{
  echo "# pi-learn run $(date '+%Y-%m-%d %H:%M:%S')"
  echo "since: $SINCE / sessions: ${#FILES[@]} / model: $MODEL / pi: $("$PI" --version 2>/dev/null || echo unknown)"
} > "$RUNLOG"

# Refresh the session index (FTS5) so the reviewer can verify entries against
# the full archive, not just the review window. Non-fatal: a stale index is OK.
python3 "$AGENT_DIR/index-sessions.py" >> "$RUNLOG" 2>&1 || \
  echo "## warning: session index update failed" >> "$RUNLOG"

if [ "${#FILES[@]}" -eq 0 ]; then
  log "no session activity since $SINCE; memory unchanged"
  date '+%Y-%m-%d %H:%M' > "$WATERMARK"
  exit 0
fi

PROMPT="$(mktemp)"
{
  cat "$PROMPT_SRC"
  echo
  echo "## Feedback (user corrections to apply; consumed on success)"
  cat "$AGENT_DIR/feedback.md" 2>/dev/null || echo "(none)"
  echo
  echo "## Current memory.md (preserve and evolve it)"
  echo '```'
  cat "$MEMORY" 2>/dev/null || echo "(none yet)"
  echo '```'
  echo
  echo "## Sessions to review (modified since $SINCE)"
  printf '%s\n' "${FILES[@]}"
} > "$PROMPT"

# Wait for the provider to be reachable (bounded; boot catch-up insurance).
BASEURL="$(jq -r '.providers.codix.baseUrl' "$AGENT_DIR/models.json" 2>/dev/null || true)"
if [ -n "$BASEURL" ] && command -v curl >/dev/null 2>&1; then
  for _ in $(seq 1 12); do
    curl -sS -o /dev/null --max-time 5 "$BASEURL" 2>/dev/null && break
    sleep 5
  done
fi

ERROUT="$(mktemp)"
OUTPUT="$(cd "$HOME" && timeout 900 "$PI" --model "$MODEL" -p "@$PROMPT" --mode text --no-mcp 2>"$ERROUT")"
RC=$?
rm -f "$PROMPT"
{
  echo "## exit: $RC"
  echo "## stderr:"
  cat "$ERROUT"
  echo "## output:"
  printf '%s\n' "$OUTPUT"
} >> "$RUNLOG"
ERRLINE="$(tail -1 "$ERROUT")"
rm -f "$ERROUT"
find "$LOGDIR" -maxdepth 1 -name '*.log' | sort -r | tail -n +$((KEEP_LOGS + 1)) | xargs -r rm -f
if [ "$RC" -ne 0 ]; then
  notify_error "headless review failed (exit $RC): $ERRLINE"
  exit 1
fi

# Successful run: archive this run's feedback into the log, then clear it.
if [ -s "$AGENT_DIR/feedback.md" ]; then
  { echo "## feedback consumed:"; cat "$AGENT_DIR/feedback.md"; } >> "$RUNLOG"
  : > "$AGENT_DIR/feedback.md"
fi

# Whole-string trim (sed is line-based and keeps leading/trailing blank lines).
TRIMMED="$OUTPUT"
TRIMMED="${TRIMMED#"${TRIMMED%%[![:space:]]*}"}"
TRIMMED="${TRIMMED%"${TRIMMED##*[![:space:]]}"}"
if [ -z "$TRIMMED" ] || grep -qx 'NO_UPDATE' <<<"$TRIMMED"; then
  echo "## outcome: success (no update)" >> "$RUNLOG"
  log "no update this run; memory unchanged"
  date '+%Y-%m-%d %H:%M' > "$WATERMARK"
  exit 0
fi

# Model may prepend prose; the document starts at the first header line.
BODY="$(printf '%s\n' "$TRIMMED" | sed -n '/^#/,$p')"
if [ -n "$BODY" ]; then
  printf '%s\n' "$BODY" > "$MEMORY.new"
  mv "$MEMORY.new" "$MEMORY"
  date '+%Y-%m-%d %H:%M' > "$WATERMARK"
  echo "## outcome: success (memory updated, $(wc -l < "$MEMORY") lines)" >> "$RUNLOG"
  log "memory updated ($(wc -l < "$MEMORY") lines)"
else
  echo "## outcome: rejected (no markdown header)" >> "$RUNLOG"
  notify_error "review produced unexpected output (no markdown header); memory unchanged"
  exit 1
fi
