#!/usr/bin/env bash
# Tests for session-state-tidy.py and the read/stop hooks, on a throwaway HOME.
# Usage: bash hooks/tests/test-session-state-tidy.sh [copy-of-real-file ...]
# Never touches ~/.claude. Exit 1 on the first failed check.
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d /tmp/ss-tidy-test.XXXXXX)
export HOME="$T/home"
mkdir -p "$HOME/.claude/hooks" "$HOME/.claude/session-state"
cp "$here/session-state-tidy.py" "$here/session-state-read.sh" "$here/session-state-stop.sh" "$HOME/.claude/hooks/"
pass=0; fail=0
ok()   { pass=$((pass+1)); echo "  ok   $1"; }
bad()  { fail=$((fail+1)); echo "  FAIL $1"; exit 1; }
tidy="$HOME/.claude/hooks/session-state-tidy.py"

# a throwaway git repo so the hooks find a project
repo="$T/repo"; mkdir -p "$repo"; git -C "$repo" init -q
repo=$(cd "$repo" && pwd -P)   # macOS /tmp is a symlink; git reports the real path
slug=$(printf '%s' "$repo" | sed 's#^/##; s#/#-#g')
sf="$HOME/.claude/session-state/${slug}.md"

echo "# 1. real-file copies: view is small, rotate loses nothing, rotate is idempotent"
for src in "$@"; do
  cp "$src" "$T/real.md"
  v=$(python3 -I "$tidy" --view --project /x "$T/real.md")
  [ "${#v}" -le 16200 ] || bad "view too big: ${#v} chars for $src"
  printf '%s' "$v" | grep -q '^## Next' || bad "view lacks ## Next"
  printf '%s' "$v" | grep -q '^## Last done' || bad "view lacks ## Last done"
  ok "view of $(basename "$src") is ${#v} chars"
  before=$(wc -c <"$T/real.md")
  python3 -I "$tidy" --rotate --project /x "$T/real.md" || bad "rotate exit"
  after=$(wc -c <"$T/real.md")
  [ "$after" -lt 24576 ] || bad "rotated file still $after bytes"
  [ -f "$T/archive/real.md" ] || bad "no archive written"
  ok "rotate $(basename "$src"): $before -> $after bytes, archive $(wc -c <"$T/archive/real.md") bytes"
  # no data loss: EVERY non-blank source line that is not a heading, '---' or
  # 'updated:' line must survive (first 60 chars) in the new file plus the archive
  python3 -I - "$src" "$T/real.md" "$T/archive/real.md" <<'EOF' || bad "data loss check"
import sys,re
src,new,arc=[open(p,encoding='utf-8',errors='replace').read() for p in sys.argv[1:4]]
hay=re.sub(r'\s+',' ',new+arc)
missing=0;total=0
for ln in src.splitlines():
    s=ln.strip()
    if not s or s=='---' or s.startswith(('#','updated:')): continue
    for k in ('Last done:','In flight:','Next:','Blockers:'):
        if s.startswith(k): s=s[len(k):].strip()
    key=re.sub(r'\s+',' ',s.lstrip('- ').strip('*').strip())[:60]
    if len(key)<4: continue
    total+=1
    if key not in hay: missing+=1; print('   missing:',key)
print(f'   checked {total} lines, missing {missing}')
sys.exit(1 if missing else 0)
EOF
  ok "no line lost from $(basename "$src")"
  cp "$T/real.md" "$T/real.1.md"
  python3 -I "$tidy" --rotate --project /x "$T/real.md"
  cmp -s "$T/real.md" "$T/real.1.md" || bad "second rotate changed the file"
  ok "rotate is idempotent"
  rm -rf "$T/archive"
done

echo "# 2. a small canonical file is left alone by rotate; view equals it (minus nothing)"
cat > "$sf" <<EOF
---
updated: 2026-10-29T09:00:00Z
project: $repo
---

## In flight
- thing A

## Next
- do B

## Blockers
None.

## Last done (newest 10; older entries in archive/${slug}.md)
- **2026-10-29 08:00 — did A**
- **2026-10-28 08:00 — did Z**
EOF
cp "$sf" "$T/small.before"
python3 -I "$tidy" --rotate --project "$repo" "$sf"
cmp -s "$sf" "$T/small.before" || bad "small canonical file was rewritten"
ok "small canonical file untouched"
[ ! -e "$HOME/.claude/session-state/archive" ] || bad "archive created for small file"
ok "no archive for small file"

echo "# 3. the stub the dirty hook writes ('updated: never') views fine"
printf -- '---\nupdated: never\nproject: %s\n---\n\n## Last done\nNot written yet.\n\n## In flight\nNothing.\n\n## Next\nNot written yet.\n\n## Blockers\nNone.\n' "$repo" > "$T/stub.md"
v=$(python3 -I "$tidy" --view --project "$repo" "$T/stub.md") || bad "stub view exit"
printf '%s' "$v" | grep -q 'Not written yet' || bad "stub view lost text"
ok "stub view"

echo "# 4. loose text blocks become dated bullets; newest block fills Next/Blockers"
cat > "$T/loose.md" <<'EOF'
updated: 2026-10-29T08:00:00Z
Last done: (session one) first thing
In flight: nothing
Next: ask Raghav
Blockers: billing

updated: 2026-10-29T08:20:00Z
Last done: (session two) second thing
with a second line

## Last done
- **2026-10-27 — old bullet**
EOF
out=$(python3 -I "$tidy" --rotate --dry-run --project /x "$T/loose.md" 2>/dev/null)
printf '%s' "$out" | grep -q '^- \*\*2026-10-29 08:20 — (session two) second thing with a second line' || bad "free block not converted"
printf '%s' "$out" | grep -A1 '^## Next' | grep -q 'ask Raghav' || bad "Next not filled from newest block that has it"
printf '%s' "$out" | grep -A1 '^## Blockers' | grep -q 'billing' || bad "Blockers not filled"
first=$(printf '%s' "$out" | grep -m1 '^- ')
case "$first" in *"08:20"*) ok "newest bullet first";; *) bad "order wrong: $first";; esac

echo "# 5. lock held by another session: rotate exits 0 and changes nothing"
cp "$T/loose.md" "$T/locked.md"; touch "$T/locked.md.lock"
python3 -I "$tidy" --rotate --project /x "$T/locked.md" || bad "locked rotate exit code"
cmp -s "$T/locked.md" "$T/loose.md" || bad "locked file changed"
ok "lock respected"; rm -f "$T/locked.md.lock"

echo "# 6. 6 parallel rotates on one big file: valid result, nothing lost"
src1=${1:-}
if [ -n "$src1" ]; then
  cp "$src1" "$T/par.md"
  for i in 1 2 3 4 5 6; do python3 -I "$tidy" --rotate --project /x "$T/par.md" & done; wait
  grep -q '^## Last done' "$T/par.md" || bad "parallel result invalid"
  n=$(grep -c '^## Archived' "$T/archive/par.md")
  [ "$n" -ge 1 ] || bad "parallel: no archive section"
  ok "parallel rotates: $n archive section(s), file $(wc -c <"$T/par.md") bytes"
  rm -rf "$T/archive"
fi

echo "# 7. read hook injects the compact view, not the file"
cp "${1:-$T/loose.md}" "$sf"
out=$(cd "$repo" && printf '{"source":"startup"}' | bash "$HOME/.claude/hooks/session-state-read.sh")
len=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.additionalContext' | wc -c)
[ "$len" -gt 200 ] || bad "read hook output too small ($len)"
[ "$len" -lt 20000 ] || bad "read hook output too big ($len)"
printf '%s' "$out" | jq -r '.hookSpecificOutput.additionalContext' | grep -q '^## Next' || bad "read hook view lacks Next"
ok "read hook injects $len chars (file is $(wc -c <"$sf") bytes)"
out=$(cd "$repo" && printf '{"source":"compact"}' | bash "$HOME/.claude/hooks/session-state-read.sh")
printf '%s' "$out" | grep -q 'Context was just compacted' || bad "compact note missing"
ok "read hook after compaction still adds the compact note"

echo "# 8. stop hook: updated big file gets rotated; stale file still blocks"
marker="$HOME/.claude/session-state/.dirty-${slug}--abc"
# marker one day old (the hook deletes markers older than 7 days), file newer than it
touch -t "$(date -v-1d +%Y%m%d%H%M 2>/dev/null || date -d yesterday +%Y%m%d%H%M)" "$marker"; touch "$sf"
before=$(wc -c <"$sf")
out=$(printf '{"session_id":"abc","cwd":"%s","stop_hook_active":false}' "$repo" | bash "$HOME/.claude/hooks/session-state-stop.sh")
[ -z "$out" ] || bad "stop hook blocked although file was updated: $out"
after=$(wc -c <"$sf")
if [ "$before" -gt 24576 ]; then [ "$after" -lt "$before" ] || bad "stop hook did not rotate ($before -> $after)"; ok "stop hook rotated $before -> $after"; else ok "stop hook let the turn end (small file)"; fi
touch "$marker"; sleep 1; touch -t 202601010000 "$sf"   # marker newer than file
out=$(printf '{"session_id":"abc","cwd":"%s","stop_hook_active":false}' "$repo" | bash "$HOME/.claude/hooks/session-state-stop.sh")
printf '%s' "$out" | grep -q '"decision":"block"' || bad "stop hook did not block a stale file"
ok "stop hook still blocks when the file is stale"

echo "# 9. rotation keeps the file's old mtime, so other sessions are still asked for their notes"
cp "${1:-$T/loose.md}" "$sf"; touch -t 202610280900 "$sf"
newer="$HOME/.claude/session-state/.dirty-${slug}--other"; touch "$newer"   # other session worked after the file
python3 -I "$tidy" --rotate --project "$repo" "$sf"
[ "$newer" -nt "$sf" ] || bad "rotate bumped the file mtime; other sessions would skip their update"
out=$(printf '{"session_id":"other","cwd":"%s","stop_hook_active":false}' "$repo" | bash "$HOME/.claude/hooks/session-state-stop.sh")
printf '%s' "$out" | grep -q '"decision":"block"' || bad "other session not asked after rotation"
ok "rotation keeps mtime; other session still asked"

echo "# 10. stub 'updated: never' plus one loose block: header takes the block's timestamp"
printf -- '---\nupdated: never\nproject: /x\n---\n\n## Last done\nNot written yet.\n\n## In flight\nNothing.\n\n## Next\nNot written yet.\n\n## Blockers\nNone.\n\nupdated: 2026-10-29T09:30:00Z\nLast done: first real entry\nNext: do the thing\n' > "$T/stubplus.md"
out=$(python3 -I "$tidy" --rotate --dry-run --project /x "$T/stubplus.md" 2>/dev/null)
printf '%s' "$out" | grep -q '^updated: 2026-10-29T09:30:00Z' || bad "header kept 'never': $(printf '%s' "$out" | head -3)"
printf '%s' "$out" | grep -q 'first real entry' || bad "loose block lost"
ok "stub + block: header updated"

echo "# 11. a loose 'updated:' line inside a section with no key lines after it keeps every line"
printf -- '---\nupdated: 2026-10-31T05:00:00Z\nproject: /x\n---\n\n(Rebuilt note before first heading)\n\n## Last done\n- **2026-10-31 — did X**\n\n## Review round 1 (subagent, 2026-10-31)\nupdated: 2026-10-31T18:53:39Z\n- Last done: PR 108 pushed\n- Next: Raghav decides\n- 2026-10-31: PR 108 MERGED\n- 2026-10-31: v62 LIVE\n' > "$T/loose-in-section.md"
out=$(python3 -I "$tidy" --rotate --dry-run --project /x "$T/loose-in-section.md" 2>/dev/null)
for k in "Rebuilt note" "PR 108 pushed" "Raghav decides" "PR 108 MERGED" "v62 LIVE"; do printf '%s' "$out" | grep -q "$k" || bad "lost: $k"; done
printf '%s' "$out" | grep -q '^  - 2026-10-31: PR 108 MERGED' || bad "follow-up bullets not under the dated heading entry: $(printf '%s' "$out" | grep -n 'PR 108 MERGED' | head -2)"
ok "loose updated: inside a section loses nothing; follow-up bullets stay with their heading"

echo "# 12. paragraph-style Last done (bold date heads, undated follow-up paragraphs) stays visible and whole"
printf -- '---\nupdated: 2026-10-26T05:45:00Z\nproject: /x\n---\n\n## Last done\n**2026-10-25: Skills audit.**\nRemoved 25 folders.\n\n**PREVIOUS (2026-09-29):**\n**2026-09-29: close-worktree run.**\nDid the safe subset.\n\n**NOT TOUCHED — real uncommitted code.**\n\n## Next\n- do B\n' > "$T/para.md"
out=$(python3 -I "$tidy" --view --project /x "$T/para.md")
printf '%s' "$out" | grep -q 'Removed 25 folders' || bad "paragraph entry missing from view"
printf '%s' "$out" | grep -q 'NOT TOUCHED' || bad "undated follow-up paragraph missing from view"
first=$(printf '%s' "$out" | sed -n '/^## Last done/,$p' | sed -n 2p); case "$first" in *2026-10-25*) ;; *) bad "newest paragraph not first: $first";; esac
n=$(python3 -I - "$tidy" "$T/para.md" <<'PY'
import sys,importlib.util
spec=importlib.util.spec_from_file_location("t",sys.argv[1]); t=importlib.util.module_from_spec(spec); spec.loader.exec_module(t)
_,_,_,_,kept,arch=t.build(open(sys.argv[2]).read()); print(len(kept)+len(arch))
PY
)
[ "$n" = 2 ] || bad "expected 2 entries, got $n (undated paragraph split off)"
ok "paragraph-style Last done visible, 2 entries"

echo "# 13. one-line '**Update <ts> (<label>):** Last done: ...' journal lines become dated entries, newest 10 kept"
{ printf -- '---\nupdated: 2026-10-31T18:18:33Z\nproject: /x\n---\n'
  for i in $(seq 10 30); do printf -- '**Update 2026-10-%02dT08:00:00Z (step %d):** Last done: did step %d. In flight: none. Next: step %d.\nupdated: 2026-10-%02dT08:00:00Z\n' $i $i $i $((i+1)) $i; done
  printf -- '\n## Last done\nold text.\n\n## Next\n- carry on\n'; } > "$T/journal.md"
out=$(python3 -I "$tidy" --view --project /x "$T/journal.md")
n=$(printf '%s' "$out" | grep -c '^- \*\*2026-10-')
[ "$n" = 10 ] || bad "expected 10 journal entries in view, got $n"
printf '%s' "$out" | grep -q '^- \*\*2026-10-30 08:00 — (step 30) did step 30.\*\*  Next: step 31' || bad "journal line not converted: $(printf '%s' "$out" | grep -m1 '^- ')"
printf '%s' "$out" | grep -q "older 'Last done' entries" || bad "no hidden-entries note"
printf '%s' "$out" | grep -q '^updated: 2026-10-' || bad "bare updated: lines after journal lines leaked into the view"
ok "journal lines -> 10 dated entries"

echo "# 14. dated section headings ('## PR #980 MERGED (orchestrator, 2026-10-31)') are Last-done entries; a big file views under the cap"
{ printf -- '---\nupdated: 2026-11-01T00:00:00Z\nproject: /x\n---\n\n## Next\n- merge\n\n'
  for i in $(seq 60 -1 1); do printf -- '## PR #%d checked (orchestrator, 2026-10-%02dT%02d:00:00Z)\nLast done: audited PR %d, %s\nNext: merge it.\n\n' $i $((i%28+1)) $((i%24)) $i "$(head -c 400 /dev/zero | tr '\0' x)"; done
  printf -- '## Standing rules\n- never force-push\n'; } > "$T/dated-heads.md"
out=$(python3 -I "$tidy" --view --project /x "$T/dated-heads.md")
[ "${#out}" -le 16200 ] || bad "view ${#out} chars over cap"
printf '%s' "$out" | grep -q '^## Last done' || bad "Last done missing"
printf '%s' "$out" | grep -q '^- \*\*2026-10-.* — PR #' || bad "dated heading not converted to an entry"
printf '%s' "$out" | grep -q '^## Standing rules' || bad "undated section lost"
printf '%s' "$out" | grep -q 'cut at' && bad "view was hard-cut"
python3 -I "$tidy" --rotate --project /x "$T/dated-heads.md"
[ "$(wc -c <"$T/dated-heads.md")" -lt 24576 ] || bad "rotate did not shrink a file made of dated sections"
grep -q 'never force-push' "$T/dated-heads.md" || bad "undated section lost in rotate"
grep -q 'PR 1,' "$T/archive/dated-heads.md" || bad "old dated section not archived"
ok "dated sections -> entries, view ${#out} chars, rotate archives them"; rm -rf "$T/archive"

echo "# 15. when undated sections alone exceed the cap, whole trailing sections are left out by name (no mid-text cut)"
{ printf -- '---\nupdated: 2026-11-01T00:00:00Z\nproject: /x\n---\n\n## Next\n- go\n\n'
  for n in Alpha Beta Gamma Delta Epsilon; do printf -- '## %s notes\n%s\n\n' $n "$(head -c 4000 /dev/zero | tr '\0' y)"; done; } > "$T/wide.md"
out=$(python3 -I "$tidy" --view --project /x "$T/wide.md")
[ "${#out}" -le 16200 ] || bad "view over cap: ${#out}"
printf '%s' "$out" | grep -q '^## Alpha notes' || bad "first section missing"
printf '%s' "$out" | grep -q 'Not shown here.*## Epsilon notes' || bad "omitted sections not named"
printf '%s' "$out" | grep -q 'cut at' && bad "hard cut used"
ok "trailing sections left out by name"

echo; echo "PASSED $pass checks, FAILED $fail. Throwaway HOME: $T"
