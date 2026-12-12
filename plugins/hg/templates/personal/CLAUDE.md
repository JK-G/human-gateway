# {{PROJECT_NAME}}

One person's own place for notes, decisions and what they know, built on the plugin `hg`. hg keeps everything in
this folder and sends nothing from it. Commands, hooks and tools come from the plugin. Write to the person
in {{CONTENT_LANGUAGE}}, in plain words.

If this session has no skill whose name starts with `hg:`, the plugin is not installed here. Say so before anything
else: without it nothing checks what is written, and no earlier version of a page is kept. Give the person these two
lines to paste, then they open this folder again:
`! claude plugin marketplace add JK-G/human-gateway` and `! claude plugin install hg@human-gateway --scope user`.
Until then you may read the notes, but write no page and start none of hg's tools by their path. An
agent started by another session ignores this paragraph.

## Map

| Path | Purpose |
|---|---|
| `vault/` | Knowledge: wiki pages by type, projects. See [vault/CLAUDE.md](vault/CLAUDE.md). |
| `vault/raw/`, `vault/inbox/`, `intake/` | The person's own source files, kept as they came in. |
| `vault/threads/` | Threads: where each topic stands and what is next. Private, written by hg. |
| `DASHBOARD.md` | The person's own view: what waits, the threads, what was kept, the topics. Generated. |
| `CLAUDE.local.md` | The person's own rules for how Claude works with them. |
| `.claude/hg.json` | Settings of this folder. |

## What the person says

| They say | Command | What happens |
|---|---|---|
| "zapisz", "keep this" | `/hg:keep` | A note, a link or a file is kept and gets a page |
| "co wiemy o ...", "what do we know about ..." | `/hg:wiki-query` | An answer from the pages |
| "co mam dziś", "what is on today" | `/hg:today` | The start of the day |
| "kończę na dziś", "I am done for today" | `/hg:dayend` | The end of the day |
| "wątek", "na czym stanęliśmy", "wróć do ...", "thread", "where did we stop" | `/hg:thread` | Where a topic stands, what is next, and a way back to it |
| "coś nie działa", "something is not working" | `/hg:doctor` | A check of this folder |

## Rules

- The boundaries are printed at session start.
- Nobody hand-edits `vault/index*.md`, `vault/log.jsonl`, `vault/journal/` or `vault/threads/log/`: tools write
  them. A card in `vault/threads/` is the person's to edit, never Claude's.

@vault/wiki/memory/index.md
@CLAUDE.local.md
