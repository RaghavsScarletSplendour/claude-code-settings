#!/usr/bin/env python3
"""Keep a per-project session-state notes file small and in one layout.

Why: by 2026-10-29 the two busiest notes files had grown to 161 KB and 181 KB.
Every session in a project appends to the same file, some as dated bullets under
"## Last done", some as loose "updated: / Last done: / In flight: / Next: /
Blockers:" text blocks with no heading. The SessionStart hook pushed the whole
file (40-45k tokens) into every new session and after every compaction, so the
notes crowded out the work and a fact inside them could not be found.

What this does:
  --view FILE     print the compact view (header, Decisions if any, In flight,
                  Next, Blockers, other sections, newest KEEP "Last done"
                  bullets). Reads only. Used by session-state-read.sh.
  --rotate FILE   rewrite FILE in the canonical layout, keep the newest KEEP
                  bullets inline, append the rest to archive/<name>.md. Used by
                  session-state-stop.sh. Nothing is deleted: every moved line is
                  in the archive. Idempotent. Locked against other sessions.
  --dry-run       with --rotate: print what would be written, change nothing.

Layout written:
  ---
  updated: <newest timestamp seen>
  project: <path>
  ---
  ## In flight / ## Next / ## Blockers / (any other sections, in file order)
  ## Last done  (newest first; older entries in archive/<name>.md)
"""
import os
import re
import sys
import time
from datetime import datetime, timezone

KEEP = 10
VIEW_CAP = 16000          # characters; the view is cut here with a note
ROTATE_AT = 24 * 1024     # bytes; stop hook rotates files bigger than this
CORE = ["In flight", "Next", "Blockers"]
TS_RE = re.compile(r"^updated:\s*(\S+)")
HEAD_RE = re.compile(r"^## (.+?)\s*$")
# a date (optional time) anywhere in a section heading: "## PR #980 MERGED (orchestrator, 2026-10-31)"
HEAD_DATE_RE = re.compile(r"(\d{4}-\d{2}-\d{2})(?:[T ](\d{2}:\d{2}))?")
# the one-line journal form: "**Update 2026-10-31T18:18:33Z (label):** Last done: ... Next: ..."
UPDATE_RE = re.compile(r"^\*\*Update (\d{4}-\d{2}-\d{2})(?:T(\d{2}:\d{2}))?\S*\s*(?:\(([^)]*)\))?:\*\*\s*(.*)$")
# an entry is a "- " bullet or a paragraph; either may open with a bold date,
# optionally behind a "PREVIOUS (" marker the older paragraph style used
BULLET_DATE_RE = re.compile(r"^(?:- )?\**(?:PREVIOUS \()?\(?(\d{4}-\d{2}-\d{2}(?:[ T]\d{2}:\d{2})?)")
FREE_KEYS = ("Last done:", "In flight:", "Next:", "Blockers:")


def parse(text):
    """Return (meta, sections, free_blocks).

    meta: {"updated": str|None, "project": str|None, "title": str|None}
    sections: list of (heading, [lines])  in file order
    free_blocks: list of dicts {"updated","Last done","In flight","Next","Blockers"}
    """
    lines = text.splitlines()
    meta = {"updated": None, "project": None, "title": None}
    sections = []
    free = []
    cur = None          # current section (heading, lines)
    blk = None          # current free block
    i = 0
    # front matter: either "---\nupdated: ..\nproject: ..\n---" or "# title\n\nupdated: .."
    if lines and lines[0].strip() == "---":
        j = 1
        while j < len(lines) and lines[j].strip() != "---":
            k, _, v = lines[j].partition(":")
            if k.strip() in ("updated", "project"):
                meta[k.strip()] = v.strip()
            j += 1
        i = j + 1
    while i < len(lines):
        ln = lines[i]
        if ln.startswith("# ") and meta["title"] is None and cur is None and blk is None:
            meta["title"] = ln[2:].strip()
            i += 1
            continue
        m = HEAD_RE.match(ln)
        if m:
            blk = None
            cur = (m.group(1).strip(), [])
            sections.append(cur)
            i += 1
            continue
        m = TS_RE.match(ln)
        if m:
            # A loose "updated:" line starts a free text block, whether it sits
            # outside any section or was appended under the last heading.
            # The title-file form ("# title\n\nupdated: ...") with no block
            # keys after it is just the file's own timestamp.
            nxt = next((l for l in lines[i + 1:i + 3] if l.strip()), "")
            nxt_key = nxt.lstrip("- ").startswith(FREE_KEYS)
            if cur is None and not nxt_key and meta["updated"] is None and not free:
                meta["updated"] = m.group(1)
                i += 1
                continue
            if not nxt_key:
                # A timestamp with no "Last done:/Next:/..." lines after it is
                # ordinary text of the current section, not a block. Keep it.
                if cur is None:
                    cur = ("Notes", [])
                    sections.append(cur)
                cur[1].append(ln)
                i += 1
                continue
            blk = {"updated": m.group(1)}
            free.append(blk)
            i += 1
            continue
        if blk is not None:
            bare = ln.lstrip("- ") if ln.startswith("- ") else ln   # "- Last done:" form
            hit = next((k for k in FREE_KEYS if bare.startswith(k)), None)
            if hit:
                blk[hit[:-1]] = bare[len(hit):].strip()
                i += 1
                continue
            if ln.strip() == "":
                i += 1
                continue
            if ln.startswith("- ") and cur is not None:
                # a plain bullet after the key lines ends the block; it is
                # section text again (e.g. "- 2026-10-31: PR 108 MERGED")
                blk = None
                cur[1].append(ln)
                i += 1
                continue
            # continuation line of the previous key; never drop text
            last = [k for k in FREE_KEYS if k[:-1] in blk]
            if last:
                blk[last[-1][:-1]] += " " + ln.strip()
            else:
                blk["Last done"] = ln.strip()
            i += 1
            continue
        if cur is None and ln.strip():
            # text before the first heading: keep it under its own heading
            cur = ("Notes", [])
            sections.append(cur)
        if cur is not None:
            cur[1].append(ln)
        i += 1
    return meta, sections, free


def ts_key(s):
    """Sortable key for an ISO-ish timestamp or date string; '' sorts oldest."""
    if not s or s == "never":   # the dirty hook's stub writes "updated: never"
        return ""
    return s.replace("Z", "").replace("T", " ")


def bullets_of(lines):
    """Group section lines into entries: a '- ' bullet (continuation lines
    attach to it, blank lines do not end it) or, for the older paragraph
    style, a run of non-blank lines separated from the next by a blank line."""
    out, para = [], False
    for ln in lines:
        if ln.startswith("- "):
            out.append([ln]); para = False
        elif not ln.strip():
            if para:
                para = False          # a blank line ends a paragraph entry
        elif para or (out and out[-1][0].startswith("- ")):
            out[-1].append(ln)        # continuation of the open bullet or paragraph
        elif out and not out[-1][0].startswith("- ") and not BULLET_DATE_RE.match(ln):
            out[-1].append(""); out[-1].append(ln); para = True   # undated paragraph: part of the entry before it
        else:
            out.append([ln]); para = True
    return ["\n".join(b) for b in out]


def bullet_date(b):
    m = BULLET_DATE_RE.match(b)
    return m.group(1) if m else ""


def build(text, keep=KEEP):
    """Return (header, core_sections, other_sections, kept_bullets, archived_bullets, meta)."""
    meta, sections, free = parse(text)
    # collect Last done bullets from all "Last done*" sections
    lastdone = []
    core = {k: [] for k in CORE}
    others = []
    for h, body in sections:
        # "**Update <ts> (<label>):** Last done: ... Next: ..." lines are journal
        # entries whatever section they sit in; lift them out (and the bare
        # "updated:" line some writers put right after each one)
        rest, prev_was_update = [], False
        for ln in body:
            m = UPDATE_RE.match(ln)
            if m:
                d, hm, label, text = m.groups()
                blk = {"updated": d + ("T" + hm if hm else "")}
                parts = re.split(r"\s*(Last done:|In flight:|Next:|Blockers:)\s*", text)
                if parts[0].strip():
                    blk["Last done"] = parts[0].strip()
                for k, v in zip(parts[1::2], parts[2::2]):
                    blk[k[:-1]] = v.strip()
                if label:
                    blk["Last done"] = f"({label}) {blk.get('Last done', '')}".strip()
                free.append(blk)
                prev_was_update = True
                continue
            if prev_was_update and TS_RE.match(ln):
                prev_was_update = False
                continue
            prev_was_update = False
            rest.append(ln)
        body = rest
        hl = h.lower()
        if hl.startswith("last done"):
            lastdone += bullets_of(body)
        elif hl.startswith("in flight"):
            core["In flight"] += body
        elif hl == "next":
            core["Next"] += body
        elif hl.startswith("blockers"):
            core["Blockers"] += body
        elif HEAD_DATE_RE.search(h):
            # a dated section ("## PR #980 MERGED (orchestrator, 2026-10-31)") is
            # one Last-done entry: heading as the bullet, body as its text
            d, hm = HEAD_DATE_RE.search(h).groups()
            b = [l for l in body]
            while b and not b[-1].strip():
                b.pop()
            while b and not b[0].strip():
                b.pop(0)
            lastdone.append("\n".join([f"- **{d}{(' ' + hm) if hm else ''} — {h}**"] + [("  " + l if l.strip() else "") for l in b]))
        elif any(l.strip() for l in body):
            others.append((h, body))
    # free blocks -> dated bullets; the newest block fills empty core sections
    free_sorted = sorted(free, key=lambda b: ts_key(b.get("updated")))
    for b in free_sorted:
        t = b.get("updated", "")
        d = t[:10] if t else ""
        hm = t[11:16] if len(t) >= 16 else ""
        head = f"- **{d}{(' ' + hm) if hm else ''} — {b.get('Last done', '').strip()}**"
        tail = []
        for k in ("In flight", "Next", "Blockers"):
            v = b.get(k, "").strip()
            if v and v.lower() not in ("none.", "none", "nothing.", "nothing", "-"):
                tail.append(f"{k}: {v}")
        lastdone.append(head + (("  " + " · ".join(tail)) if tail else ""))
    # an empty core section takes its text from the newest free block that has it
    for k in CORE:
        if any(l.strip() for l in core[k]):
            continue
        for b in reversed(free_sorted):
            v = b.get(k, "").strip()
            if v:
                core[k] = [v]
                break
    # newest timestamp
    cands = [meta["updated"] or ""] + [b.get("updated", "") for b in free]
    newest_ts = max(cands, key=ts_key) if cands else ""
    # Newest first. Dated bullets sort by date (desc); within one date the
    # earlier position in the file wins, because writers prepend the newest.
    # Undated bullets go last, in file order.
    indexed = list(enumerate(lastdone))
    dated_part = sorted((t for t in indexed if bullet_date(t[1])),
                        key=lambda t: (bullet_date(t[1]), -t[0]), reverse=True)
    undated_part = [t for t in indexed if not bullet_date(t[1])]
    ordered = [b for _, b in dated_part] + [b for _, b in undated_part]
    kept, archived = ordered[:keep], ordered[keep:]
    return meta, newest_ts, core, others, kept, archived


def render(meta, newest_ts, core, others, kept, archive_name, project, omitted=()):
    out = ["---", f"updated: {newest_ts or 'never'}", f"project: {project}", "---", ""]
    for k in CORE:
        body = [l for l in core[k]]
        while body and not body[0].strip():
            body.pop(0)
        while body and not body[-1].strip():
            body.pop()
        out += [f"## {k}"] + (body if body else ["Nothing."]) + [""]
    out += [f"## Last done (newest {KEEP}; older entries in archive/{archive_name})"]
    out += kept if kept else ["Not written yet."]
    out.append("")
    for h, body in others:
        b = list(body)
        while b and not b[-1].strip():
            b.pop()
        out += [f"## {h}"] + b + [""]
    if omitted:
        out += [f"(Not shown here, to stay under {VIEW_CAP} characters; open the file for them: "
                + "; ".join(f"## {h}" for h in omitted) + ")", ""]
    return "\n".join(out)


def archive_path(statefile):
    d = os.path.join(os.path.dirname(statefile), "archive")
    return os.path.join(d, os.path.basename(statefile))


PROJECT_ARG = None  # set from --project PATH by the hooks, which know the repo path


def project_of(meta, statefile):
    if PROJECT_ARG:
        return PROJECT_ARG
    if meta.get("project"):
        return meta["project"]
    return "(unknown; pass --project PATH)"


class Lock:
    def __init__(self, path, timeout=5.0):
        self.path = path + ".lock"
        self.timeout = timeout

    def __enter__(self):
        t0 = time.time()
        while True:
            try:
                fd = os.open(self.path, os.O_CREAT | os.O_EXCL | os.O_WRONLY)
                os.write(fd, str(os.getpid()).encode())
                os.close(fd)
                return self
            except FileExistsError:
                try:
                    if time.time() - os.path.getmtime(self.path) > 60:
                        os.unlink(self.path)  # stale lock from a dead session
                        continue
                except FileNotFoundError:
                    continue
                if time.time() - t0 > self.timeout:
                    raise TimeoutError("state file locked by another session")
                time.sleep(0.1)

    def __exit__(self, *a):
        try:
            os.unlink(self.path)
        except FileNotFoundError:
            pass


def view(statefile):
    text = open(statefile, encoding="utf-8", errors="replace").read()
    meta, newest_ts, core, others, kept, archived = build(text)
    aname = os.path.basename(statefile)
    proj = project_of(meta, statefile)
    note = (f"\n({len(archived)} older 'Last done' entries are not shown here; the file still holds them until the next rotation.)\n"
            if archived else "")
    shown = list(others)
    body = render(meta, newest_ts, core, shown, kept, aname, proj) + note
    while len(body) > VIEW_CAP and shown:
        shown.pop()           # leave out whole sections from the end, newest-first order kept
        omitted = [h for h, _ in others[len(shown):]]
        body = render(meta, newest_ts, core, shown, kept, aname, proj, omitted) + note
    if len(body) > VIEW_CAP:
        body = body[:VIEW_CAP] + f"\n[... cut at {VIEW_CAP} characters; open the file for the rest]\n"
    return body


def rotate(statefile, dry_run=False):
    with Lock(statefile):
        mtime0 = os.path.getmtime(statefile)
        text = open(statefile, encoding="utf-8", errors="replace").read()
        meta, newest_ts, core, others, kept, archived = build(text)
        aname = os.path.basename(statefile)
        new = render(meta, newest_ts, core, others, kept, aname, project_of(meta, statefile))
        if dry_run:
            sys.stdout.write(new)
            sys.stderr.write(f"\n[dry-run] {len(text)} -> {len(new)} bytes; {len(kept)} kept, {len(archived)} to archive\n")
            return 0
        if new == text:
            return 0
        if os.path.getmtime(statefile) != mtime0:
            return 0  # another session wrote meanwhile; the next stop retries
        if archived:
            apath = archive_path(statefile)
            os.makedirs(os.path.dirname(apath), exist_ok=True)
            stamp = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
            with open(apath, "a", encoding="utf-8") as f:
                f.write(f"\n## Archived {stamp} ({len(archived)} entries, newest first)\n")
                f.write("\n".join(archived) + "\n")
        tmp = statefile + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            f.write(new)
        os.replace(tmp, statefile)
        # Keep the old modification time. The stop hook lets a turn end when the
        # file is newer than that session's own work marker; a fresh mtime here
        # would excuse every other session in the project from writing its notes.
        os.utime(statefile, (time.time(), mtime0))
        return 0


def main(argv):
    global PROJECT_ARG
    args = list(argv[1:])
    if "--project" in args:
        k = args.index("--project")
        PROJECT_ARG = args[k + 1] if k + 1 < len(args) else None
        del args[k:k + 2]
    files = [a for a in args if not a.startswith("--")]
    if len(files) != 1 or not args or args[0] not in ("--view", "--rotate"):
        sys.stderr.write(__doc__)
        return 2
    statefile = files[0]
    if not os.path.isfile(statefile):
        sys.stderr.write(f"session-state-tidy: no such file {statefile}\n")
        return 0
    if argv[1] == "--view":
        sys.stdout.write(view(statefile))
        return 0
    return rotate(statefile, dry_run="--dry-run" in argv)


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv))
    except TimeoutError as e:
        sys.stderr.write(f"session-state-tidy: {e}\n")
        sys.exit(0)  # never block a hook on a lock
