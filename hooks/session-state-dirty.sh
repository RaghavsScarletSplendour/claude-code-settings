#!/usr/bin/env bash
# PostToolUse (Bash|Edit|Write|MultiEdit|NotebookEdit): the turn did real work
# in this project, so its session-state file must be updated before the turn
# ends. Touch a per-session marker; session-state-stop.sh compares the marker's
# time with the state file's. Never blocks: exit 0 always.
#
# W38-W40 retro (2026-10-04): the marker used to be one file per PROJECT, shared
# by every session in it. Session A's work marked the project dirty, so session B
# was blocked at its next stop with nothing of its own to record. Sep 17 - Oct 4:
# 132 of 421 blocks (31%) came after the blocked session had done no work since
# its last update; for 82 of them another session in the same project provably
# did. The marker is now per session. A missing session_id falls back to the old
# shared marker, so the rule never gets weaker than before.
input=$(cat)
# the tool call that updates the state file itself is not "work": an Edit/Write
# whose file_path is under the session-state dir, or a Bash command that names
# it, must not re-mark the project dirty (else every turn is blocked once)
target=$(printf '%s' "$input" | jq -r '.tool_input.file_path // .tool_input.command // ""' 2>/dev/null)
case "$target" in
  *".claude/session-state"*|*"session-state/"*) exit 0 ;;
esac
# session ids are uuids; strip anything else so the id is always a safe file name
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
# 2026-10-21: only 17 of ~476 project folders had a state file, because nothing
# ever wrote the first one and this hook skipped projects without one. Now the
# first real work in such a project creates a stub. The stub is dated 2000-01-01,
# so the marker below is newer and session-state-stop.sh asks this session to
# fill it in. Robot sessions never create one: nobody reads their notes, and a
# headless run cannot answer the edit prompt (the W37-W38 capture failure).
# A `.no-state-<slug>` file in the state dir opts a project out.
if [ ! -f "$statefile" ]; then
  [ -n "${RETRO_CAPTURE_AUTO_RUNNING:-}" ] && exit 0
  [ "${ECC_HOOK_PROFILE:-standard}" = "minimal" ] && exit 0
  [ "${ECC_SKIP_OBSERVE:-0}" = "1" ] && exit 0
  case "${CLAUDE_CODE_ENTRYPOINT:-}" in sdk*) exit 0 ;; esac
  [ -e "$dir/.no-state-${slug}" ] && exit 0
  # the two robot kinds saved like normal sessions (see weekly-retro SKILL.md)
  transcript=$(printf '%s' "$input" | jq -r '.transcript_path // ""' 2>/dev/null)
  if [ -f "$transcript" ]; then
    first=$(head -n 50 "$transcript" | jq -r 'select(.type=="user" and .isMeta != true)
      | .message.content | if type=="array" then (map(select(.type=="text") | .text) | join(" ")) else . end' 2>/dev/null | head -1)
    case "$first" in
      "Below is extracted text"*|"Review this change for security vulnerabilities"*) exit 0 ;;
    esac
  fi
  mkdir -p "$dir" 2>/dev/null
  # noclobber: if another session wrote the file a moment ago, keep its notes
  ( set -C; printf -- '---\nupdated: never\nproject: %s\n---\n\n## Last done\nNot written yet.\n\n## In flight\nNothing.\n\n## Next\nNot written yet.\n\n## Blockers\nNone.\n' \
      "$mainrepo" > "$statefile" ) 2>/dev/null && touch -t 200001010000 "$statefile" 2>/dev/null
  [ -f "$statefile" ] || exit 0
fi
touch "$dir/.dirty-${slug}${sid:+--$sid}" 2>/dev/null
exit 0
