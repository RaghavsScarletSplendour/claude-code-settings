---
description: Tear down a git worktree safely in any repo — refuse to destroy unmerged work, free its ports, remove the tree, delete the branch, prune. Never rm -rf.
argument-hint: [worktree-name] [--force]
---

# /close-worktree

Teardown gets hand-dictated every time ("clean up this worktree and brach", "deletr this
worktree") and the debt accumulates — in one repo it had reached **12 live worktrees, 43
local branches, 6 merged-but-undeleted**. This does it correctly, in any repo.

Works standalone: it does **not** assume the worktree was made by `/new-worktree`.

## ⚠️ The two ways this destroys real work — read before running

1. **A worktree's `node_modules` / `.venv` / `vendor` may be symlinks into the main
   checkout's** (a common bootstrap trick, and exactly what this repo's `/new-worktree`
   does). `rm -rf "$WT/frontend/node_modules/"` — with the trailing slash — then deletes
   **main's deps through the link**. **Never `rm -rf` a worktree.** Always
   `git worktree remove`, which removes the link and not its target.
2. **Deleting a worktree with uncommitted or unpushed work is unrecoverable** — there is no
   reflog for a commit that was never made. So this **refuses by default**, and only
   proceeds when the work is provably safe or you pass `--force`.

## Inputs

- `$1` = worktree name or path. If omitted, target the worktree the shell is currently in.
  If that resolves to the **main checkout**, stop, print `git worktree list`, and ask —
  never guess which one to delete, and never delete the main checkout.
- `--force` — proceed despite dirty/unmerged work. State exactly what will be lost first.
- There is no "close all" mode, on purpose (Raghav, 16 Dec 2026). Orchestrator chats keep
  queue files, worker copies and local test setups in worktrees whose PR is already merged,
  and an idle or archived chat does not show as open. Close worktrees one at a time, by name.

## Sandbox (hit in ~21 closes, 2–12 Dec 2026)

The sandbox lets a session write only inside its own folder. So these always fail inside it:
`git worktree remove`, `git worktree prune`, `git branch -d/-D` (they write the main repo's
`.git`), the `rm` of audit files in the main checkout, and `git fetch`. Run each of them
outside the sandbox at once — do not try it inside first — and say so in one line. Run the
read-only checks (step 1, step 2) inside the sandbox as usual.

## Steps

1. **Resolve the repo and the target — from the cwd, not a hardcoded path.**
   ```bash
   MAIN=$(git rev-parse --path-format=absolute --git-common-dir); MAIN=$(dirname "$MAIN")
   git -C "$MAIN" worktree list
   ```
   Match `$1` against that list (worktrees may live under `worktrees/`, `.claude/worktrees/`,
   or anywhere). If it matches nothing, show the list and stop.

   **Resolve the default branch, then prove it exists** — `origin/HEAD` goes stale and lies.
   (Verified: `~/.claude` has `origin/HEAD -> origin/master` while its only branch is `main`.
   Trusting it blindly makes every merge check below compare against a branch that isn't
   there, and the gate fails open.)
   ```bash
   pick_default() {
     for c in "$(git -C "$MAIN" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null | sed 's|^origin/||')" main master; do
       [ -n "$c" ] || continue
       if git -C "$MAIN" rev-parse --verify --quiet "refs/heads/$c" >/dev/null; then echo "$c"; return; fi
     done
     return 1
   }
   DEFAULT=$(pick_default) || { echo "❌ can't determine the default branch — pass it explicitly"; exit 1; }
   echo "default branch: $DEFAULT"
   ```
   If no candidate resolves to a real local branch, **stop and ask** — do not fall back to a
   guess, because every safety check in step 2 is measured against `$DEFAULT`.

2. **Safety gate — this is the whole point of the command.** Compute all three, print them,
   and **stop unless all are clean** (or `--force` was given):
   ```bash
   WT=<resolved path>; BR=$(git -C "$WT" rev-parse --abbrev-ref HEAD)
   git -C "$WT" status --porcelain                                  # (a) uncommitted changes?
   git -C "$WT" log --oneline "$DEFAULT".."$BR"                     # (b) commits not on the default branch?
   git -C "$WT" log --oneline @{upstream}..HEAD 2>/dev/null         #     ...and not pushed?
   git -C "$MAIN" branch --merged "$DEFAULT" | grep -qx "  $BR" && echo MERGED || echo NOT-MERGED
   ```
   **The exception that keeps this usable:** a bootstrap commit left by `/new-worktree`
   (subject matching `chore: init worktree …`, which only rewrites a dev port) is **not real
   work**. If that is the *only* unmerged commit, treat the branch as clean and proceed
   without `--force`. It must never reach the default branch anyway.

   If there IS real work, print exactly what would be lost — branch, commit subjects, dirty
   files — and ask. Do not soften this into "looks fine".

   **Unsaved edits under `.claude/` are discarded without asking** (Raghav, 16 Dec 2026:
   "discard ... dont ask me"). A session often edits a command or skill in its worktree
   (PR #1130 close, 11 Dec: two uncommitted `.claude/` edits blocked the close). Name the
   files in one line ("Discarded unsaved edits: .claude/commands/pr-audit.md"), then:
   ```bash
   git -C "$WT" checkout -- .claude/ && git -C "$WT" clean -fd -- .claude/
   ```
   Then run this step's check again. This applies only to `.claude/`: any other unsaved or
   unpushed work still stops the close as above.

   **From here on, `$MAIN`, `$WT`, `$BR`, and `$DEFAULT` mean the concrete values you just
   resolved above — not a shell variable you expect to survive into a new command.** Each
   step below is its own fenced code block, and each one you run is a fresh shell with no
   memory of the last (this environment says so explicitly: "shell state does not persist
   between commands"). If you run steps one block at a time, substitute the literal
   resolved path/branch name into each block yourself before running it. Only leave the
   `$WT`/`$BR`/`$MAIN` references as-is if you're pasting the remaining steps together into
   one Bash call. This matters most for step 4's Docker cleanup below — an empty `$WT` there
   degrades a safe, narrow match into one that matches nearly every container on the
   machine, which is exactly the failure its own guard exists to catch. Treat that guard as
   a backstop, not a substitute for carrying the real value forward.

3. **Free its ports**, if the worktree recorded any (`/new-worktree` writes `.worktree-ports`;
   otherwise skip — don't go hunting for processes to kill):
   ```bash
   [ -f "$WT/.worktree-ports" ] && . "$WT/.worktree-ports"
   for P in "${BACKEND_PORT:-}" "${VITE_PORT:-}"; do
     [ -n "$P" ] && lsof -ti tcp:"$P" | xargs -r kill 2>/dev/null
   done
   ```

4. **Remove the tree — with `git worktree remove`, never `rm -rf`** (see the symlink trap).
   First drop `/pr-audit`'s own untracked report if it was written *inside* the worktree —
   `/pr-audit` writes `tasks/audit_<branch>.md` relative to its cwd, and an untracked file
   makes `git worktree remove` refuse without `--force` (hit 2026-08-31, PR #617 audit: "step 4
   said it would delete the file but didn't"). Only this exact pattern, only if untracked:
   ```bash
   if [ -n "$WT" ]; then
     for f in "$WT"/tasks/audit_*.md; do
       [ -f "$f" ] || continue
       git -C "$WT" ls-files --error-unmatch "$f" >/dev/null 2>&1 && continue   # tracked: leave it
       rm "$f" && echo "removed untracked audit report $f"
     done
   fi
   git -C "$MAIN" worktree remove "$WT"      # --force ONLY if step 2 passed or --force was given
   git -C "$MAIN" worktree prune
   ```

   **Also clean up a lingering `/pr-audit` report — and never keep a copy.** `/pr-audit`
   writes `tasks/audit_<branch>.md`, where `<branch>` has every `/` turned into `-`
   (branch `feat/foo` → `audit_feat-foo.md`). The file can sit in the main checkout and
   survive teardown. Raghav's standing rule: **audit reports are NOT saved.** Delete the
   report, and do **not** copy any of its content to the scratchpad, `/tmp`, memory, shared
   memory, or anywhere else. Plan no "save notes" step.

   **Delete the audit memory note too, in full.** Do not ask, and move nothing out of it.
   Read the PR number from each report **before** you delete the report (no report: use the
   PR of this branch). Then list that PR's notes, `rm` each one, and remove its `MEMORY.md`
   line. Touch no other PR's note. No PR number: delete no note, and say so.
   **Another open chat on the same PR keeps its note.** Two audit chats can work on one PR
   (12 Dec: two `pr-audit-1159-*` chats). Before the `rm`, check `list_sessions` for another
   open chat whose cwd or title names this PR. If one exists, delete no note for this PR and
   say which chat holds it.
   ```bash
   MEM="$HOME/.claude/projects/$(printf '%s' "$MAIN" | sed 's|[^A-Za-z0-9]|-|g')/memory"
   ls "$MEM"/*pr<NUMBER>-*audit*.md 2>/dev/null
   ```

   Get the name right: use the **dash form**, and if the worktree was on a detached HEAD
   (`$BR` is `HEAD`), use the remote branch that points at that commit instead. Run this
   **before** step 4's `worktree remove` if you need `git -C "$WT"` to still work; otherwise
   pass the branch name in by hand. Only delete **untracked** files:
   ```bash
   if [ -n "$MAIN" ] && [ -n "$BR" ]; then
     NAME="$BR"
     if [ "$NAME" = "HEAD" ] && [ -d "$WT" ]; then
       NAME=$(git -C "$WT" branch -r --points-at HEAD 2>/dev/null | grep -v ' -> ' | sed 's|^ *origin/||' | head -1)
     fi
     if [ -n "$NAME" ]; then
       SAFE=$(printf '%s' "$NAME" | tr '/' '-')
       for AUDIT_FILE in "$MAIN/tasks/audit_$SAFE.md" "$MAIN/tasks/audit_$NAME.md"; do
         [ -f "$AUDIT_FILE" ] || continue
         git -C "$MAIN" ls-files --error-unmatch "$AUDIT_FILE" >/dev/null 2>&1 && continue  # tracked: leave it
         rm "$AUDIT_FILE" && echo "removed untracked audit report $AUDIT_FILE"
       done
     fi
   fi
   ```
   If a branch name cannot be found (detached HEAD with no remote branch), list the untracked
   `$MAIN/tasks/audit_*.md` files and **ask** before deleting any — other open audits may own them.

   **Remove the audit's throwaway databases too.** Use the same PR number as the audit note.
   Match only the exact names `audit<PR>`, `audit<PR>_*` (databases) and `audit<PR>-*`
   (containers). Never delete any other database. List other `audit*` leftovers and ask.
   ```bash
   PR=<NUMBER>
   case "$PR" in
     ''|*[!0-9]*) echo "no PR number - removing no audit database" ;;
     *)
       # 1. helper containers first: they hold the database open
       docker ps -a --format '{{.Names}}' | grep -E "^audit${PR}-" | while IFS= read -r c; do
         docker rm -f "$c" </dev/null && echo "removed audit container $c"
       done
       # 2. then the databases. dropdb has no --force, so a database in use stays.
       docker ps --format '{{.Names}}' | grep '^supabase_db_' | while IFS= read -r server; do
         docker exec "$server" psql -U postgres -d postgres -Atc \
           "select datname from pg_database where datname ~ '^audit${PR}(_[a-z0-9_]+)?\$'" </dev/null |
         while IFS= read -r db; do
           docker exec "$server" dropdb -U postgres "$db" </dev/null \
             && echo "dropped $db in $server" || echo "kept $db in $server (see the error)"
         done
       done
       ;;
   esac
   ```

   **Also stop any Docker containers still bound to this worktree's path** (local Supabase
   dev stacks are the common case — `supabase_db_<project>`, `supabase_studio_<project>`,
   etc.). **Do NOT stop containers by project name or a blanket `docker system prune`** — in
   repos like jdjones-platform, ALL worktrees share ONE local Supabase compose project
   (`jdjones_store_order_automation`), so a same-named container may currently be serving a
   *different, still-open* worktree. The only safe check is the container's actual bind-mount
   source path: since `$WT` no longer exists on disk after step 4's `worktree remove`, any
   container still mounted from inside it is unambiguously orphaned by *this* teardown, and
   nothing else on the machine can be pointing at that exact now-deleted path.
   **This safety argument only holds if `$WT` is actually set.** If you're running each code
   block as a separate command (shell state doesn't persist between them here), re-resolve
   `$WT` at the top of this block rather than assuming it survived from step 2 — an empty
   `$WT` turns the match into "contains `/`", which is every container on the machine. The
   guard below refuses to run rather than risk that:
   ```bash
   if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
     if [ -z "$WT" ]; then
       echo "WT is empty — skipping Docker cleanup rather than risk matching unrelated containers"
     else
       STALE=$(docker ps -a --format '{{.ID}} {{.Names}}' | while read -r id name; do
         docker inspect "$id" --format '{{range .Mounts}}{{.Source}}{{"\n"}}{{end}}' 2>/dev/null \
           | while IFS= read -r src; do
             case "$src" in
               "$WT"|"$WT"/*) echo "$id $name"; break ;;
             esac
           done
       done)
       if [ -n "$STALE" ]; then
         echo "Docker containers still bound to the removed worktree — stopping:"
         echo "$STALE"
         echo "$STALE" | awk '{print $1}' | xargs -r docker rm -f
       fi
     fi
   fi
   ```
   The `case` match (not `grep -F "$WT/"`) catches both "mounted at exactly `$WT`" and
   "mounted at a subpath of `$WT`" — a plain `grep -F "$WT/"` misses the exact-path case,
   which is the common shape for a bare `volumes: - .:/workspace` bind mount.
   Skips silently if Docker isn't installed or isn't running. This only removes stale
   containers left behind by the worktree, not live infra.

5. **Delete the branch.** `-d` refuses to delete unmerged work — that refusal *is* the
   safety, so do not reach for `-D` on your own:
   ```bash
   git -C "$MAIN" branch -d "$BR" || echo "branch '$BR' not merged — kept. Use -D only if you meant to discard it."
   ```

6. **Delete leftover merged branches — every run, without asking.** A leftover branch has
   all its commits on the default branch on GitHub, no worktree has it checked out, **and no
   open chat uses it** (orchestrator chats keep side branches). Local branches only: never
   delete a branch on GitHub. Compare with `origin/$DEFAULT`, not the local copy, which is
   often far behind. This also catches a branch that step 5 refused.

   First call `list_sessions` (limit 500) for the open chats. Fill in both lists below from
   it, then run the block as one command. If you cannot list the chats, delete nothing.
   ```bash
   KEEP=$(mktemp "${TMPDIR:-/tmp}/keep.XXXXXX")    # bare mktemp fails inside the sandbox
   # one quoted word per open chat: its cwd. No here-documents: an indented end line breaks them.
   for cwd in '<cwd of chat 1>' '<cwd of chat 2>'; do
     case "$cwd" in */worktrees/*) f=${cwd##*/worktrees/}; echo "claude/${f%%/*}" ;; esac
     # every branch that chat was ever on, from its transcripts
     find "$HOME/.claude/projects/$(printf '%s' "$cwd" | sed 's|[^A-Za-z0-9]|-|g')" -maxdepth 1 \
       -name '*.jsonl' -exec grep -ohE '"gitBranch":"[^"]+"' {} + 2>/dev/null | cut -d'"' -f4
   done > "$KEEP"
   [ -s "$KEEP" ] || { echo "no open-chat list — deleting no branches"; exit 1; }
   # one quoted word per open chat: its branch
   printf '%s\n' '<branch of chat 1>' '<branch of chat 2>' >> "$KEEP"
   git -C "$MAIN" fetch --quiet origin "$DEFAULT" || echo "fetch failed — using the last known origin/$DEFAULT"
   BASE="origin/$DEFAULT"
   git -C "$MAIN" rev-parse --verify --quiet "$BASE" >/dev/null || BASE="$DEFAULT"
   git -C "$MAIN" for-each-ref refs/heads --merged "$BASE" --format='%(refname:short)%09%(worktreepath)' \
     | while IFS=$'\t' read -r name wtpath; do      # never call it `path`: zsh ties that to PATH
         [ -z "$wtpath" ] || continue
         case "$name" in "$DEFAULT"|main|master|staging) continue ;; esac
         grep -qxF -- "$name" "$KEEP" && { echo "kept, an open chat uses it: $name"; continue; }
         git -C "$MAIN" branch -D "$name"          # -D is safe: --merged "$BASE" already proved it
       done
   ```

7. **Report:** worktree removed (path) · branch deleted or kept-and-why · ports freed ·
   audit report and audit note deleted (name them; confirm no copy was kept) · leftover branches deleted (count) ·
   worktrees remaining · branches remaining.

## Notes

- If a worktree is already gone from disk but still listed, `git worktree prune` alone fixes it.
- Some repos keep worktrees in more than one directory. Go by `git worktree list`, not by
  guessing a path.
