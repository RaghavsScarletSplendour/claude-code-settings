---
name: ci-babysit
description: >
  Own the whole PR-CI loop in one shot instead of making the user poll. Use this whenever the
  user asks to trigger or watch CI on a pull request — "comment /ok-to-test", "ok to test",
  "watch CI", "watch the gates", "check CI status", "check the checks", "tell me when it's
  green", "monitor the pipeline" — or right after you push commits to a branch with an open PR.
  Also use it when the user comes back with "check again": that phrase means the loop was NOT
  babysat and this skill should take over now. One invocation = trigger + background watch +
  a single final report (pass/fail + failing-job diagnosis + migration census). Never make the
  user ask twice.
---

# CI Babysit

## Why this exists

Hand-driving CI is the most repeated interaction in this user's sessions — "comment
/ok-to-test" → "watch the ci gates" → "what's it at now" → "check again" → "all three
green?". Each poll costs a round-trip and
attention. The whole loop is mechanical and should cost the user exactly one message.

The second most repeated question, usually asked the moment CI goes green or the PR merges,
was "does this PR have migrations / do I need to apply anything?" — so the final report
answers it unprompted.

## The loop

1. **Identify the PR.** From an explicit number if given, else `gh pr view --json number,url`
   on the current branch. If there's no open PR, say so and stop — don't guess.

2. **Trigger the gate if asked.** If the request includes ok-to-test (or the checks are
   sitting in a "waiting for approval" state), post it:
   ```bash
   gh pr comment <N> --body "/ok-to-test"
   ```
   Post it once. If a fresh `/ok-to-test` already exists on the latest commit, don't re-post.

3. **Watch in the background — never foreground-poll in chat.** Start a background Bash:
   ```bash
   gh pr checks <N> --watch --interval 30
   ```
   Caveat: right after `/ok-to-test`, checks may not be registered yet and `--watch` can exit
   immediately with "no checks". Handle that inside the same background command — retry until
   checks appear (bounded, ~5 min) before starting the watch. Tell the user in one line that
   you're watching and will report when it settles, then keep working or yield the turn.

   **Old "skipping" rows are not a result.** Before `/ok-to-test`, the checks list shows
   skipped runs from the earlier push. `--watch` sees them as done and exits at once. This
   ended the watch early on PRs 1148, 1173 and 1177 (Dec 7–12). So:
   - Note the head commit (`gh pr view <N> --json headRefOid`) and the time of the
     `/ok-to-test` comment.
   - Wait until a run exists for that commit, created after that time:
     `gh run list --commit <sha> --json databaseId,createdAt,status`.
   - Watch each run ID on its own line (`gh run watch <id> --exit-status`). Never join IDs into
     one value: on PR 1163 that broke the watch.
   - If the head commit changes while you watch, stop and say so. The approval and the runs
     reset; the old result is not valid for the new commit.

4. **One final report when it settles.** When the background watch exits:
   - **Green:** say so in one line, then answer the next question before it's asked:
     *"Migrations in this PR: none"* or list each migration file with where it must be
     hand-applied (staging / prod), since in these repos merged ≠ applied.
     To census: `gh pr diff <N> --name-only` filtered for migration paths
     (`migrations/`, `alembic/`, `supabase/migrations/` — whatever the repo uses).
   - **Red:** name the failing check, pull its log tail
     (`gh run view <run-id> --log-failed`), and give a one-paragraph diagnosis: what failed,
     whether it's the PR's fault or a flake, and the concrete next step. If it looks like a
     flake, say so and offer a single retry — don't silently rerun.
   - **Red: is it this PR, or was main already red?** This comparison was done by hand in
     about 24 audits (Dec 2–12). Do it the same way every time:
     1. List the failed test names: `gh run view <run-id> --log-failed`.
     2. Find the last 3–5 finished runs of the same workflow on main:
        `gh run list --branch main --workflow <workflow> --status completed --limit 5`.
     3. Label each failed test:
        - **ALREADY RED ON MAIN** — the same test failed the same way in 2 or more main runs.
        - **KNOWN FLAKE** — it is in the list below.
        - **THIS PR** — not seen on main, or it touches the changed files.
     4. Report a short table: test, label, the run IDs that prove it.
     5. Re-run only KNOWN FLAKE gates, once (`gh run rerun <id> --failed`). If still red,
        name the owner and give the evidence. Never re-run more than once.
   - **Known flakes are kept per project, not here** (this skill is used in every repo). Look
     for the repo's list before labeling: in jdjones-platform it is in
     `.claude/commands/pr-audit.md` §4. No list in the repo → use only the two other labels.
   - **Runs never start, or fail in the first seconds with a billing or spending-limit
     message:** this is a GitHub billing block, not a test result. Say "GitHub billing block —
     only you can fix it in GitHub settings". Do not report pass or fail. Do not wait for it.

5. **Don't stop early.** "Check again" from the user means this skill failed. The background
   watch plus its completion notification is the contract: the user should be able to walk
   away after one message.

## Notes

- Plain language in reports: "the test robot", "green/failed", never raw CI jargon the user
  didn't use first (per global CLAUDE.md).
- This skill watches and reports; it never merges. Raghav merges every PR himself on GitHub
  (his rule, 16 Dec 2026). Do not offer to merge; end with "ready for you to merge" or not.
- If the user asked to also apply migrations after merge, that is a prod-write path — the
  database-reviewer / prod-write-guard rules apply as usual.
