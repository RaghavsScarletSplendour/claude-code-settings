#!/usr/bin/env bash
# Stop: refuse to end a turn that did work in this project until the project's
# session-state file has been updated since (Raghav, 2026-09-06: "update the
# session state automatically every time"). The dirty marker is touched by
# session-state-dirty.sh on every Bash/Edit/Write; a state file NEWER than the
# marker means the update happened. Never loops: when Claude is already
# continuing from this hook (stop_hook_active), it lets the turn end.
#
# W38-W40 retro (2026-10-04): the marker is now per session (see
# session-state-dirty.sh), so a session is only blocked for its OWN work.
# The retro capture worker's nested `claude -p` has no user to approve the
# state-file edit; blocking it turned the digest into a permission request
# (every capture failure Sep 7 - Oct 3), so it is let through explicitly.
input=$(cat)
active=$(printf '%s' "$input" | jq -r '.stop_hook_active // false' 2>/dev/null)
[ "$active" = "true" ] && exit 0
[ -n "${RETRO_CAPTURE_AUTO_RUNNING:-}" ] && exit 0
sid=$(printf '%s' "$input" | jq -r '.session_id // ""' 2>/dev/null | tr -cd 'A-Za-z0-9-')
cwd=$(printf '%s' "$input" | jq -r '.cwd // ""' 2>/dev/null)
[ -n "$cwd" ] && [ -d "$cwd" ] || exit 0
cd "$cwd" 2>/dev/null || exit 0
git rev-parse --is-inside-work-tree >/dev/null 2>&1 || exit 0
common=$(git rev-parse --git-common-dir 2>/dev/null)
top=$(git rev-parse --show-toplevel 2>/dev/null)
case "$common" in
  /*) mainrepo=$(dirname "$common") ;;
  *)  mainrepo=$(cd "$top" && cd "$(dirname "$common")" && pwd) ;;
esac
slug=$(printf '%s' "$mainrepo" | sed 's#^/##; s#/#-#g')
dir="$HOME/.claude/session-state"
statefile="$dir/${slug}.md"
marker="$dir/.dirty-${slug}${sid:+--$sid}"
# A worktree session of the repo that holds the state file itself (~/.claude)
# cannot edit it: the desktop app refuses edits to the main checkout from a
# worktree. Blocking would demand an edit that can never land, so let it end.
case "$statefile" in
  "$mainrepo"/*) [ "$top" != "$mainrepo" ] && exit 0 ;;
esac
# per-session markers pile up (one per session); drop week-old ones
find "$dir" -maxdepth 1 -type f -name '.dirty-*--*' -mtime +7 -delete 2>/dev/null
[ -f "$statefile" ] && [ -f "$marker" ] || exit 0
# the state file was rewritten after the last piece of work: nothing to do,
# except keep it small. 2026-10-29 (W44 retro): files had grown to 161/181 KB
# because every session appends and nothing ever trimmed. Over 24 KB, move the
# "Last done" entries beyond the newest 10 to session-state/archive/<name>.md.
# Nothing is deleted. The tidy script locks the file against other sessions and
# gives up silently if it cannot get the lock; the next stop tries again.
if [ "$statefile" -nt "$marker" ]; then
  tidy="$HOME/.claude/hooks/session-state-tidy.py"
  if [ -f "$tidy" ] && [ "$(wc -c <"$statefile")" -gt 24576 ] && command -v python3 >/dev/null 2>&1; then
    python3 -I "$tidy" --rotate --project "$mainrepo" "$statefile" >/dev/null 2>&1 || true
  fi
  exit 0
fi
jq -cn --arg sf "$statefile" \
  '{decision:"block", reason:("This turn did work in this project but " + $sf + " was not updated since. Before ending the turn: update its Last done / In flight / Next / Blockers and the `updated:` ISO-8601 UTC timestamp line (a short, factual entry is enough), then stop again.")}'
exit 0
