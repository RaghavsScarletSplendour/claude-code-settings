---
name: queue
description: >
  Turn on the queue way of working for the rest of this chat. Findings, results and decisions
  go into one queue file, not into the chat; the chat says only "N items wait in the queue";
  on "next" Raghav gets one short item at a time, most important first; an item leaves the
  queue only when he acknowledges it. Starts only when Raghav types /queue.
disable-model-invocation: true
argument-hint: "[off]"
---

# Queue

Raghav reads on his phone. He cannot take in or answer five findings in one message, and
findings he did not answer got lost (MSP Steel and Auto emerson SO chats, 4 and 12 Dec 2026).
The queue fixes both: the chat stays short, and nothing leaves until he says so.

This mode stays on for the rest of the chat, also after the chat is summarized. `/queue off`
turns it off; the queue file stays.

## 1. Find or make the queue file

1. Look for a queue file that already exists in this project: `*QUEUE*.md` in the current
   folder and at the top of the project (for example `MSP-QUEUE-FOR-RAGHAV.md`,
   `retro/RETRO-QUEUE.md`). If one exists, use it. Do not start a second one.
2. If none exists, make `QUEUE-FOR-RAGHAV.md` at the top of the project.
3. If the current folder is a temporary copy of the project (a worktree), say so in one line:
   the file goes away when that copy is closed.
4. Do not commit the file unless Raghav asks.
5. Say once: "Queue is on. File: `<path>`. N items wait."

Put this note in the session notes (or the project memory) so a summarized chat still knows:
"Queue mode is on in this chat. File: `<path>`. Read it before answering."

## 2. What goes in the queue

Into the queue, not into the chat:
- side findings you notice while you do the task,
- results of background work (test runs, subagents, other sessions),
- decisions or questions that wait for Raghav,
- each question from one long message of his that needs work before it can be answered.

Not into the queue:
- **The answer to what he just asked.** Answer it in the chat, in a few lines.
- **Something that stops work or risks harm now** (live data at risk, money, a message about
  to go out, a deleted file). Say it at once in one line, and also add it to the queue.

## 3. The file format

One section per item. Keep the newest numbering; never reuse a number.

```markdown
## Open

### 3. <short title in screen words>
Added: <date>. Needs: <your decision | just a yes that you read it>.
<2–4 short sentences: what, why it matters to the team or the business.>
Options (only if a decision): 1. <what changes>  2. <what changes>. My pick: <n>, because <one line>.

## Done

### 1. <title>
Done <date>. Raghav: "<his words>".
```

Order the Open items most important first: harm or blocked work, then decisions, then
information. Re-order when a new item comes in.

## 4. In the chat

- End a reply with "N items wait in the queue." only when N > 0. Nothing more about them.
  Say the count once per message (the first "Queue is on" line counts as that one).
- On "next" or "queue": give the top open item only. Use the heading
  "**Queue item k of N: <title>.**", the short text, and the options. Then stop and wait.
- Do not give a second item until he answers or says "next" again.
- His answer → do what it says, move the item to Done with his words, then say
  "N items wait in the queue."
- "skip" → the item stays open; move it below the next one and give the next one.
- "list" → titles only, one line each, numbered.
- He says he does not understand → the fault is the wording. Explain again with one made-up
  example in the words he sees on screen. Do not repeat the same label.

## 5. Long messages with many questions

When Raghav sends one long message (often by voice) with answers and questions mixed:
1. Split his decisions from his questions. Record the decisions in the queue's Done section
   with his words. Do not ask them again.
2. Questions that need a look at the code or data: check them first (subagents on a cheaper
   model, never on the main model).
3. Add each question as an Open item: his words, the plain answer, one example, and the
   decision it needs, if any.
4. In the chat: "I recorded N decisions. M questions wait in the queue." Then wait for "next".

## Why each rule exists

- One item per message: several at once gets "Too much text" and no answers.
- Items stay until acknowledged: unanswered items were lost before.
- Urgent harm said at once: a queue must never hide a live problem.
