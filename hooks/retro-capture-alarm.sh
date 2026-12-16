#!/usr/bin/env bash
# SessionStart hook — say out loud when the retro archive has stopped writing notes.
#
# W41-W42 retro (2026-10-18): the archive tool's command-line Claude was signed out from
# Oct 15 to Oct 18. 14 sessions got no note, and 7 of them are lost for good, because the
# desktop app deletes a session's log when the session is deleted. The same sign-out
# happened Sep 13-16. Both times the only signal was capture-failures.log, which nobody
# opens. This hook turns that log into one visible line at the start of each session.
#
# Fires only when the newest failure is NEWER than the newest archive note (so it goes
# quiet by itself once one note is written again) and is less than 7 days old.
set -uo pipefail
# The archive tool's own hidden `claude -p` run must not get this text in its prompt.
[ -n "${RETRO_CAPTURE_AUTO_RUNNING:-}" ] && exit 0
retro_dir="${RETRO_DIR:-$HOME/.claude/retro}"
log="$retro_dir/capture-failures.log"
[ -s "$log" ] || exit 0

last_fail=$(tail -1 "$log" | awk '{print $1}')                        # 2026-10-18T07:58:34Z
case "$last_fail" in 20[0-9][0-9]-*T*Z) ;; *) exit 0 ;; esac
fail_epoch=$(date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$last_fail" +%s 2>/dev/null \
  || date -u -d "$last_fail" +%s 2>/dev/null) || exit 0
now=${RETRO_ALARM_NOW:-$(date +%s)}
[ $((now - fail_epoch)) -lt 604800 ] || exit 0

newest_note=0
for f in "$retro_dir"/20*-W*.md; do
  case "$f" in *RETRO-REPORT*|*jdjones-skills*) continue ;; esac
  [ -f "$f" ] || continue
  m=$(stat -f %m "$f" 2>/dev/null || stat -c %Y "$f" 2>/dev/null || echo 0)
  [ "$m" -gt "$newest_note" ] && newest_note=$m
done
[ "$fail_epoch" -gt "$newest_note" ] || exit 0

# Count failed sessions after the newest note, and name the cause in the user's words.
since=$(date -u -r "$newest_note" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "@$newest_note" +%Y-%m-%dT%H:%M:%SZ)
recent=$(awk -v s="$since" '$1 > s' "$log")
n=$(printf '%s\n' "$recent" | grep -o 'sid:[0-9a-f-]*' | sort -u | grep -c .)
# Sign-in first: "this login reached its time limit" also contains the word "limit".
if printf '%s\n' "$recent" | tail -3 | grep -qE 'Failed to authenticate|OAuth|auth login'; then
  fix="The command-line Claude is signed out. Fix: open Terminal and run: claude auth login"
elif printf '%s\n' "$recent" | tail -3 | grep -qE "hit your .*limit|usage limit"; then
  fix="The usage limit is reached. Notes start again after the limit resets."
else
  fix="See ~/.claude/retro/capture-failures.log for the reason."
fi
msg="Retro archive is not saving session notes. $n session(s) since $since have no note. $fix Sessions you delete before the fix are lost for good."

jq -cn --arg m "$msg" '{systemMessage:$m, hookSpecificOutput:{hookEventName:"SessionStart",additionalContext:("Tell the user this in your first reply, in one line: " + $m)}}'
exit 0
