# Human Gateway

`hg` is a second brain, as a Claude Code plugin: for one person first, and for a department when it sets up a shared folder. Claude works from your own context, kept as files you can read: a wiki it builds from the notes, links and files you keep with one sentence ("zapisz", "keep this").

A new folder starts as one person's own. It needs no account anywhere but Claude: no GitHub, no sign-in and no git name or email. hg keeps everything in that folder and sends nothing from it. That sentence covers hg's own tools. A cloud service that copies the folder copies your notes with it, and what you paste in the chat reaches the model provider, as in any Claude session. [Known limits](#known-limits) has the rest.

A department shares through a folder set up as shared from the start (`/hg:setup --shared`). There a page goes to the department's repository through `/hg:publish`. First an automatic check, then a private preview of exactly what goes out and what was left out, then your own yes. What the department approves is held by gates. A gate names the approved pages and the person who answers for them, and it reopens when a page or an outside source it rests on changes. A personal folder cannot be turned into a shared one yet.

That route is a rule Claude is given, not a lock. Plain `git commit` and `git push` still work, for an agent and for a person. What the tools do guarantee is narrower, and [Known limits](#known-limits) says exactly what.

The repository holds only the department's content. Commands, hooks and tools come from the plugin. A gate's outside source can be a task or a board in another system. When an approved page changes, or a source is seen to have changed, the gate shows as `reopened` in `/hg:today`, in `DASHBOARD.md` and at the start of each session. Integrations are nodes you plug in: a messenger (Slack, Microsoft Teams or any JSON webhook), project platforms and a calendar. An agent that works between sessions and a backup of source files are listed as not available yet.

To start, follow [QUICKSTART.md](QUICKSTART.md) (in Polish): its first part is the personal folder, its second part the shared one. A personal folder needs Claude (the Code tab of the desktop app, or Claude Code), Python 3.9 or newer, and on Windows Git for Windows, because the hooks and `hg-tool` run in its bash. On macOS a personal folder works without git. [docs/hg-probe.md](docs/hg-probe.md) (in Polish) is a separate check of what a Claude environment can do, run before hg is installed. A shared folder also needs git and the GitHub CLI, which signs you in to GitHub. `/hg:setup` and `/hg:doctor` also use it for the messenger: to check that the secret exists, to send a test message and to read how the last run ended. `/hg:setup` offers to install what is missing with winget or Homebrew. In a shared folder it also asks for a git name and email when none is set, because a commit and an approval need them.

| Command | What it does |
|---|---|
| `/hg:start` | Sets up this folder as one person's own place for notes (a personal folder) when the person says "zacznij" or "start". It asks one question, what the person works on now, and one more only when the folder already holds files or another place for notes is recorded on this computer. |
| `/hg:setup` | Checks the computer and creates the workspace. In a folder that is not set up yet it creates a personal folder through `/hg:start`, unless given `--shared`. Never overwrites a file. `--update` updates the plugin. `--nodes` lists the nodes and plugs in the ones you choose. |
| `/hg:keep` | Keeps a note, a link or a file in one step when the person says "zapisz" or "keep this", and has the page written in the same turn. Also adds a rule for how Claude works with the person, and finishes what was kept with no page yet ("dokończ zapisane"). |
| `/hg:init` | Reads `intake/` and pasted links, writes a context map, asks at most 5 questions, drafts wiki pages and gates, then hands over to `/hg:publish`. In a personal folder it asks nothing about readers, drafts no gate and hands over to nothing. |
| `/hg:today`, `/hg:dayend` | Start and end of the day. `/hg:today` also refreshes the marks of the outside sources the session can read. |
| `/hg:import-source`, `/hg:ingest` | Bring a source into `vault/raw/` on this computer and turn it into wiki pages, also on this computer, through a validated change plan. |
| `/hg:wiki-query` | Asks the wiki a question. It leaves out pages that were withdrawn or replaced by another. |
| `/hg:thread` | Keeps your threads: where each topic stands and what is next. Claude calls it when a session leaves a lasting trace, and when you ask where a topic stands ("na czym stanęliśmy"), want to return to one ("wróć do ..."), undo an entry ("cofnij") or change which folders are recorded. |
| `/hg:gate` | Creates, lists and approves gates, and adds or removes their outside sources. In a personal folder it says that approvals belong to sharing, which is not available there yet. |
| `/hg:publish` | Checks what changed, writes a private preview of exactly what goes out and what was left out, and commits on your own yes. `withdraw <page>` takes a published page out. In a personal folder it says, in one sentence, that sharing from a personal folder is not available yet. |
| `/hg:doctor` | Checks the workspace. |

## Your own files

Six folders stay on your computer and outside git: `intake/` (what you drop in for `/hg:init`), `vault/inbox/` (notes and files waiting to come in), `vault/raw/` (the sources brought in), `vault/daily/` (daily notes), `vault/threads/` (your [threads](#threads)) and `.gateway/` (the tools' working files: previews, left-out reports, change plans, session records, earlier versions of pages). The template's `.gitignore` keeps them out; `vault/threads/` also holds its own `.gitignore`, so it stays out in a shared folder made by an older plugin too. `hg-tool raw-add`, the only writer of `vault/raw/`, refuses when git does not ignore its destination, and `hg-tool scan --git`, on your computer and in CI, reports any tracked file in these folders as `private`.

A page cites a source by a reference such as `src:meetings:2026-01-15:3fa94c1e`: the kind, the date and 8 hex digits of the file's sha256. It is computed from the file, so no list of references is kept anywhere. On your computer, `hg-tool raw-ref --say <ref>` says where the file is. A colleague who asks where a page comes from is told that the source is private, with its kind and date. They also hear that the file stayed with the person who brought it in, and that the page's change history shows who published the page. No path is shown.

There is no backup and no history of these files. A lost disk loses them; the pages made from them stay.

## A personal folder

A folder is personal when `.claude/hg.json` says `"mode": "personal"`. Any other value, a missing key or a broken
file means shared, so every folder made before this key existed stays as it was. `hg-tool mode` prints `personal`,
`shared`, or `none` when the folder has no `.claude/hg.json`. Only `hg-tool setup --personal` writes the key; no
command changes it afterwards. Sharing from a personal folder is not built: `/hg:publish` and `/hg:gate` answer
there that it is not available yet.

- `hg-tool setup --personal` creates the folder from `templates/workspace`, with the texts of `templates/personal`
  in place of the ones that speak of the department, and without `AGENTS.md`, `gates/`, `.github/` (no copies for
  CI) and the `/setup` skill. `hg.json` gets `"timezone": "local"`, the computer's own clock. It creates
  `CLAUDE.local.md` for the person's own rules, which the personal `CLAUDE.md` imports.
- It refuses, and creates nothing, when the folder lies inside another repository, when the folder is a repository
  of its own with a commit, when the folder holds files and `--here` is not given, when an entry already has a name hg needs (`vault`, `intake`, `CLAUDE.md` and a few
  others), and when another place for notes is recorded on this computer and `--new` is not given. With `--here`
  the names already at the top of the folder go into `.git/info/exclude`, never into the tracked `.gitignore`.
  Without `--root` the folder is the current one, never the top of a repository it lies in.
- `--focus '<text>'` adds a project named after the person's words. The skill passes a name of two to five words; a
  longer text is cut at a whole word, at 80 characters. The slug, which starts the file name of every page about the
  topic, has at most 24 characters, or the longer form or a number when another topic already has it. In a shared
  folder `--focus` adds nothing.
- The run that creates `hg.json` also prints the session rules as `context` lines, because the session-start hook of
  that first session ran before the file existed. When the plugin was loaded for this session only
  (`claude --plugin-dir`) and no installation covers the folder, it prints `plugin<TAB>session` and a question, and
  the skill offers to install the plugin for the whole account.
- `CLAUDE.md` of both kinds of folder tells Claude what to do in a session with no `hg:` skills: say that the plugin
  is missing and how to install it, and write no page. Without the plugin nothing else tells it.
  Folders set up before this line existed do not get it: setup never changes a file that is there.
- Git is used silently when it is there: `git init` and the ignore rules. Nothing is ever committed. Only the
  folder's own `.git` counts. Without git a personal folder still works: `vault/raw/` then takes files with no
  ignore check, because nothing can be committed. In a personal folder `bin/hg-tool` finds the root from the current
  folder, so the tools start no git to find it; so does a folder with no `.git` at or above it.
- What a personal folder shows says nothing about sharing: the session rules, `hg-tool today-data` (the keys
  `gates`, `sources`, `agent_approvals` and `unpublished` are left out), `DASHBOARD.md` (no gates and no activity),
  `hg-tool nodes` (calendar and backup only), `hg-tool doctor` (no `gh`, messenger, scanner, marketplace or gate
  checks; a missing git is a warning) and the index. `tests/solo/words.py` holds the word list the tests apply.
  In a folder with no `.claude/hg.json`, `hg-tool today-data` prints only `"mode": "none"`, the places for notes
  and the sentence that points to them.
- In a personal folder `hg-tool publish check`, `commit` and `withdraw` exit 2, and the Bash guard blocks `git`
  commands that record or send changes (commit, push, pull, merge, rebase, cherry-pick, am, revert, remote).
- The places for notes on this computer are listed in the file `places` in `~/.cache/hg`, one path per line, the one
  used last at the end, so a second folder set up on the same computer is asked about once, with the place used last.
  Each session started in a personal folder moves it to the end, so a renamed folder is found under its new name. A
  folder under the computer's temporary folder is never listed.

### Keeping a note

`/hg:keep` works in both modes. The person pastes a note or a link, or names a file, and says "zapisz". The skill
writes pasted text to `vault/inbox/keep-<name>.md` and runs `hg-tool keep`, which brings it into `vault/raw/`
through `hg-tool raw-add` (the same scan, the same privacy rule) and prints the sentence to show. Then the librarian
writes the page in the same turn, and `hg-tool keep --status <ref>` says which page cites the source.

- The tool decides what it may change, from where the file is: hg's own capture (`vault/inbox/keep-*.md`, deleted
  after the call), a person's file in `vault/inbox/` or `intake/` (never changed; it leaves its folder once kept),
  or a file elsewhere (copied, never touched). Pages, raw files and anything under `.claude/`, `.gateway/` or
  `.git/` are refused.
- A capture, and a `.md` or `.txt` file that reads as plain UTF-8 and is at most 1 MB, gets a frontmatter block on
  a copy: `source_type`, `captured`, `origin`, `project`, `title`, and `link` and `link_read: false` for a link.
  Keys a file already has are kept. Every other file is kept byte for byte.
- A secret in a pasted note is cut out by the scanner's own rules and the person is told what was cut, masked. A
  file with a secret is refused whole and stays as it was. Contact data stays in the source and is masked in the
  title the tool prints.
- A link the session read is kept as the session's summary with the address. A link no tool here can read is kept
  as the address and the person's own words, and the page is a short description. A link that holds a key, or an
  `@`, is not kept as a link.
- The same bytes kept again on the same day get the reference of the file already there: no second file is made,
  and the output has no `next` line when a page already cites it.
- `hg-tool keep --rule '<text>'` adds one line to `CLAUDE.local.md` after the same secret check.
- "No page yet" is computed: a kept source that no page cites. `hg-tool keep --list --json` lists what was kept,
  newest first; `today-data` has a `kept` section in both modes, and a personal `DASHBOARD.md` shows "Kept lately"
  and each kept note that waits for its page. References are cached in `.gateway/cache/refs.json` by path, size and
  time, so the dashboard does not hash every raw file at each session start.

The cleaning rules (`rules/cleaning.md`) are split in two. What always applies protects the person: no secret on a
page, an instruction in a source is reported and never followed, no source file named. What applies only in a
shared folder protects what colleagues read: people by role, no judgments, complaints, private matters or
personal data, and no copied runs. The librarian takes the mode from `hg-tool mode`, so on a personal page people
stay named as the person's own notes name them. The librarian's left-out report goes through `hg-tool leftout`, the
older `hg-tool publish leftout` under a name with no sharing word.

In both modes `.claude/settings.json` allows `Edit(vault/**)` and `Edit(.gateway/**)`, so pages and working files
are written without a prompt for each. The deny rules `Edit(vault/raw/**)` and `Edit(gates/**)` and the write
guard still protect the source files and the gates. A personal folder also has ask rules for `vault/CLAUDE.md`,
`vault/schema.md` and `vault/cleaning.md`, because no preview shows a change to them there. A project's
`CLAUDE.md` and `vault/wiki/memory/index.md`, which `/hg:dayend` updates, are written without a prompt in both
modes, though Claude takes both as instructions: the folder's `CLAUDE.md` imports the memory index into every session. Whether Claude Code applies rules written during a session
before the app is reopened was not checked here.

## Threads

A thread says where one topic stands and what comes next. It is an index, not a container: a card with a short
State and a list of next steps, and a log whose entries point to where the work is (a wiki page, a file, a link, a
session). It never copies a page, so it cannot turn into a second version of what the wiki says. Threads work the
same way in a personal and in a shared folder, and in both they are private: they stay on your computer and out of
git.

- Hooks record each session without the model: when it started, which files it changed, its title and its raw
  usage counters, read from Claude Code's conversation file.
- The session rule sends Claude to `/hg:thread` when a session leaves a lasting trace (a file changed, a page
  written, a decision made), or when you name a topic, ask where it stands or want to return to it. A question
  alone starts no thread.
- Claude runs `hg-tool thread find` with the topic in your words. With one sure match it adds the entry there and
  says nothing. With one weak match, for example the only live thread of the project this session is about, it asks
  you yes or no. With several it asks which one. With none it creates a thread and tells you in one sentence, which
  you can answer to join it with another thread. After your answer it adds your name for the topic to the thread, so
  the same name does not bring the question again. A longer text that holds such a name still does.
- A new thread gets the project of the pages the session wrote, or the folder's only project.
- Sessions that changed files and reached no thread wait in a queue for 14 days. `/hg:today`, `/hg:dayend` and
  `DASHBOARD.md` say how many there are, and "przypisz sesje" ("sort my sessions") goes through them one at a time.
- `/hg:today` and `DASHBOARD.md` list the live threads, newest first, with their next step. At session start Claude
  gets the same list (at most `threads.contextMax`, 25 by default); in a folder outside the hg folder only the
  threads of that folder.
- `hg-tool thread start <thread>` prints a `claude` command and a `claude-cli://` link that opens a terminal with
  the prompt filled in. It launches nothing: you start the session with your own Enter. The new session reads the
  thread's current brief first, and again each time it is resumed, because a copy in its system prompt would go
  stale. Earlier conversations of the thread that are still on this computer are listed with their
  `claude --resume` commands.

Who decides. Claude may create a thread, add entries, rewrite its State, add and tick subtasks, and set the stage
`now` or a field that a person did not set last. Any other stage, a rename, a join, removing a subtask or another
name, an undo and every change of what is recorded need `--by person`, which Claude adds only after your word. You
may edit a card in any editor; the next `hg-tool thread` command logs your change as a hand edit. Claude may not:
the write guard and the Bash and PowerShell guards stop it.

Undo at the source. Before Claude's file tools change a page under `vault/wiki/` or `vault/projects/`, the write
guard saves the page as it was. An entry logged with `--made <page>` names that earlier version.
`hg-tool thread undo <entry> --by person` first says what will change and what depends on the page, and on your
yes restores the earlier version, or sets `status: retracted` on a page the session created. Nothing is deleted,
and the undo is an entry of its own, so it can be undone too. An entry that only points to something is unlinked;
the file or link it names is not touched. `/hg:wiki-query` checks the pages it found with `hg-tool page-status`,
leaves out retracted pages and follows `superseded_by` to the page that replaced one.

Which sessions are recorded:

- With nothing set, only sessions in an hg folder, each into that folder.
- `/hg:thread` changes it for the whole computer through `hg-tool thread scope`: `home` names the hg folder that
  keeps the threads of sessions in other folders, `link <folder>` adds a folder, `linked` records only the hg folder
  and the linked ones, `all` records every session on the computer and first asks which folders to leave out and
  which never to record. `exclude <folder>` leaves a folder out and deletes its session records. `never <folder>`
  adds a folder that is never recorded again: no command takes it off that list. A path that ends in `*` also
  covers the folders beside it whose name starts the same way, such as a worktree or a copy.
- The first session in a folder that is newly recorded starts with one sentence that says so and how to leave the
  folder out ("nie zapisuj tego folderu").
- A run with no person (`claude -p`, a scheduled task) gets no thread rule, keeps a small record of its own and is
  never listed. Subagents and workflow agents count as part of the session that started them.
- `"threads": {"record": false}` in `.claude/hg.json` turns recording off for that folder: no session records and
  no earlier versions of pages.

| Command | What it does |
|---|---|
| `hg-tool thread new`, `find`, `log`, `attach` | Create a thread; find one by its title, another name, a page, a phrase, a folder or a tag; add an entry; attach a session |
| `hg-tool thread state`, `stage`, `sub`, `rename`, `alias`, `set`, `merge` | Change the card. `merge` joins one thread into another and moves or deletes nothing |
| `hg-tool thread list`, `show`, `brief`, `start` | Read threads. `brief` is what a session reads; `start` prints how to begin a session in a thread |
| `hg-tool thread sessions` | The recorded sessions. `--no-thread` is the queue; `--dismiss <id> --by person` takes a session out of it |
| `hg-tool thread scope` | Which folders this computer records |
| `hg-tool thread undo`, `depends`, `forget` | Undo an entry; list what depends on a page; delete the saved earlier versions of a page |
| `hg-tool page-status <page>...` | Whether a page is active, superseded or retracted, and the page to use instead |

The commands print tab-separated lines, then `say` lines that `/hg:thread` copies to you word for word. Exit 0 is
done, 1 refused, 2 a wrong command line.

| File | What it holds |
|---|---|
| `vault/threads/<id>.md` | The card. You may edit it; the tools keep the keys they do not know |
| `vault/threads/log/<id>.jsonl` | The log, one entry per line, only appended to |
| `.gateway/sessions/` | One record per session, the lines the hooks append, and the usage rows. Moved to `archive/` 60 days after a session ended, never deleted |
| `.gateway/history/` | The earlier versions of pages: an index and the saved copies |
| `.gateway/threads/` | The copy of each card as the tool last wrote it (to see a hand edit), the start files, the lock and the cache of the queue of sessions with no thread |
| `~/.cache/hg/record-scope` | Per computer: home, the mode, and the linked, left-out and never-recorded folders. `HG_RECORD_DATA` moves this folder; hooks and commands read the same one |
| `~/.cache/hg/record-seen`, `~/.cache/hg/beat/` | The folders already told that they are recorded, and the time of the last Stop per outside folder |

`vault/threads/` is a private folder for the scanner and the publish check, and a page that names a card's path is
refused like one that names a raw file. `/hg:doctor` reports an error when git does not ignore it. Settings in
`.claude/hg.json`, all optional: `threads.record` (`true`), `threads.contextMax` (`25`), `threads.historyDays`
(`90`, how long an earlier version no entry names is kept) and `threads.usageEveryMinutes` (`5`, the least time
between two reads of the conversation file at Stop).

The usage counters are kept per model message: the model, the tokens by kind (input, cache writes for 5 minutes
and for 1 hour, cache reads, output) and the time, counted once per message id. A prompt you typed adds one row
with its time and no text. No message text, prompt or tool result is stored, no price is computed, and no command
shows these numbers yet.

## Publishing

Pages, gates and log lines are written on your computer first. They reach the department's repository through `/hg:publish`, or when you write "opublikuj". `/hg:init`, `/hg:ingest`, `/hg:gate`, `/hg:dayend` and filing an answer from `/hg:wiki-query` all end there.

1. `hg-tool publish check` stages what changed, or only the paths you name, and checks every added line and every new file name: secrets, contact data and file types (the scanner), files from the private folders, file names with invisible characters, text files not saved as UTF-8, names of your source files, the department's word list (`publish.words`, empty until the department fills it), mentions of pages that are not going out, lines shaped like instructions to an assistant, hidden text, and runs of 12 words copied from a file on this computer. Any finding stops the publication.
2. It writes a preview to `.gateway/outgoing/<id>.md`, a file that stays on your computer. It has one line per check saying whether it ran, then what the model left out of the pages, then the files that steer every colleague's assistant (`CLAUDE.md`, `.claude/`, `vault/cleaning.md` and the others), then the full text that goes out.
3. The checks take their settings from the published and the staged `.claude/hg.json`, the stricter of the two, so a publication cannot switch off its own checks. The folders they read (`paths`) must be the same on disk, in the published and in the staged copy, or nothing is checked or committed.
4. You are asked twice: the question in `/hg:publish`, then Claude Code's own prompt before `hg-tool publish commit` runs (a `permissions.ask` rule in `.claude/settings.json`).
5. `hg-tool publish commit <id>` makes the commit. It refuses when what is staged is not the bundle of that id, when the preview on disk is not the one the tool writes for it, when a check finds something on the second run inside the command, or when git has no `user.email`. The message is fixed: a subject, the paths, and the trailers `Hg-Publish`, `Hg-Bundle` and `Hg-Checks`. No text from an agent or a person goes into it.
6. The skill then sends the commit with `git push`. When the department has newer changes, it runs `git pull` and pushes again. When both sides changed the same place, Claude joins the two texts, shows you the result and asks once more; that joined text is committed with git and is not checked.

To correct a published page, change it and publish again. `hg-tool publish withdraw <page>` takes a published page out of the current version, and the deletion goes out the same way. Both leave the earlier text in the change history. The librarian follows the cleaning rules in the plugin's `rules/cleaning.md`, all of them in a shared folder; a department adds its own in `vault/cleaning.md` and its word list in `publish.words`.

## Nodes

A node is one optional integration. There are five: the messenger, project platforms, a calendar, an agent and a backup. A personal folder lists only the calendar and the backup. `hg-tool nodes` prints one line for each, in the content language, and `hg-tool nodes --json` gives the same list as data. An empty node says what plugging it in would add. `/hg:setup --nodes` shows the list and walks through the nodes you pick, and `/hg:doctor` ends its report with it.

- The messenger is the department's channel, described below.
- Project platforms are the systems where tasks and boards live. `hg-tool nodes declare projects clickup,jira` records them. A table of nine platforms (ClickUp, Jira, Asana, Trello, Linear, GitHub, Notion, monday.com, Miro) names the field of an item that is proposed as its mark, and `hg-tool nodes watch <link>` prints it, so `/hg:gate` and `/hg:init` know which field to watch. hg never opens the link: only a session with its own tool for that platform reads it.
- The calendar has nothing to declare. `/hg:today` uses a calendar tool when the session has one.
- An agent that works between sessions and a backup of source files are listed as not available yet.

Declarations live under `nodes` in `.claude/hg.json`, which is tracked. Outside the repository the tool checks one thing: whether the messenger's secret exists, by name, through `gh`. Which tools a session has is something only the session knows: it reports that with a fixed sentence, and nothing stores it.

## The messenger node

The department's repository can post to one channel when a gate starts to wait for approval. The channel is `nodes.messenger.type` in `.claude/hg.json`: `slack`, `teams` (a Microsoft Teams webhook made with the Workflows app, sent as one Adaptive Card) or `webhook` (any https address that takes `{"text": ...}`). With no type declared nothing is sent. `/hg:setup` adds a second workflow, `hg-notify.yml`. It sends one message per gate when a push to the default branch turns it into a draft or reopens it. When more than five start to wait in one push, it sends one list instead. On workday mornings it sends one list, when something waits or has an outside source with no recent recorded check. It needs GitHub Actions and one repository secret, `HG_NOTIFY_WEBHOOK_URL`, which holds the channel's address, whichever channel it is. The plugin holds no address. `/hg:setup --nodes` walks the repository's owner through it. It ends with a test message, the only proof that messages arrive. `hg-tool nodes` calls the messenger plugged in when the declaration, the workflow and the notifier are in the department's repository as this computer last saw it and the secret exists. The messages are fixed sentences, the same on every channel, in Polish when the content language is Polish and in English otherwise. No model writes them, and a gate title loses its markup, its `@` signs and every prefix such as `https://` before it is sent.

## What it does not do

- It does not replace the systems a department already uses. Spreadsheets, Word files, slides and design files stay where they are, and the repository keeps a summary and a link.
- It builds no connectors. `/hg:init` reads a link only if the session already has a read tool for that system. Otherwise the link is kept and the context map records the gap.
- The tool never fetches an outside source. Only the person's own agent reads it, with a read tool the session already has, and records what it read with `hg-tool gate observe`.
- It does not prove that a person read what was approved. An agent may approve on a person's account, and that person answers for the content. No hook blocks approvals and there is no separate bot identity.
- It does not block a commit made with git. The session rule sends every commit through `/hg:publish`, and nothing enforces it (see the limits below).
- It keeps no copy and no history of your own source files.
- It does not guarantee that a page is clean. The checks match patterns, and the model's cleaning is help.

## Known limits

The route to the repository:

- Nothing enforces this route. An agent can commit and push with plain `git`. Of `git commit` and `git push`, the settings deny only the forms that skip hooks or force a push, and the Bash guard lets `git commit` through. "Check, preview, yes" is a rule Claude is given at session start and in the skills. It holds only while the agent keeps to it, and a commit made another way passes no check on that computer. CI then runs the scanner only, after the push.
- The yes in the chat is part of the same rule. The skill asks it with AskUserQuestion, and nothing proves that the person read the preview or could open it.
- What the tools do guarantee is narrower. `hg-tool publish commit <id>` commits only the bundle the preview showed, only with that preview on disk unchanged, only when every check passes again, and always with the fixed message. Claude Code asks the person before a command that matches `Bash(hg-tool publish commit *)` runs, while that `ask` rule is in `.claude/settings.json` (`/hg:doctor` warns when it is missing). The rule matches the command text: another spelling of the same command, with two spaces or quotes, matches only the allow rule `Bash(hg-tool *)` and runs with no prompt. How the prompt behaves in each of Claude Code's permission modes is up to Claude Code and was not tested here.
- An agent with a tool that writes to GitHub directly, such as a GitHub connector or `gh api`, can change the repository with no local commit and no check.

Gates:

- An agent can still run `hg-tool gate approve` directly. The rule that it approves only when the accountable person asked is written in the command and is not enforced.
- `via` (person or agent) is what the approver declares. `by` is the git identity set on that machine, which git does not verify. Git history and `/hg:today` show afterwards what happened.
- A gate covers files in one repository.
- The guards on `gates/` and `vault/raw/` stop honest mistakes. A script can still write there, they let a call through when its payload cannot be parsed, and `HG_GUARD_BYPASS=1` turns them off.

Outside sources on a gate:

- A mark (a source's last-modified time or version) is a statement, like `via`. The tool cannot check it, because it never fetches. An agent can record a wrong mark. The guards against that are the fixed field, the refusal of a date in the future, and git history. A wrong mark can reopen a gate and cannot close one.
- "A person stated it" is also only a declaration. A statement about a source is whatever a session ran with `--declare`; nothing proves a person made it. It cannot close a reopened gate, but it does keep a gate from showing as unchecked.
- The mark is text from an outside system and passes through a shell line the agent writes. The tool takes only letters, digits, spaces and `. , : + / _ = -`, and the Bash guard blocks any other shape of that line. The guard is a hook: it fails open when it cannot parse its input and is off under `HG_GUARD_BYPASS=1`. A mark with other characters cannot be recorded, and that source is then watched by a person's statement.
- The baseline is the first recorded reading, not the state the summary was written from. A change between writing the summary and the first reading is never seen, for example when a source is added to a gate days later.
- When an approval rests on a person's statement, the first tool reading after it becomes the baseline. A change between the statement and that reading is not seen.
- A change in an outside system is noticed only when someone's session reads that source: in `/hg:today` or before an approval. If nobody runs a session, nobody notices; after N days (`gates.sourceCheckDays`, default 7) the gate shows as unchecked.
- Every surface shows what is recorded in the clone it runs in. A check that was made and not published and sent is invisible to everyone else.
- A source with no reported time or version, or one no session can read, is watched only by a person's statement.
- A mark covers the whole item. A comment or a status change in a task moves it and reopens the gate even when the approved content did not change.
- A link with a key, a token or an address in it cannot be a source. The person uses a link without that part.
- Everyone has to update the plugin before the first gate gets a source. An older plugin ignores sources: it shows a gate as approved that the new one and the department's channel show as reopened or unchecked, and an approval made with it records no sources, so the gate reopens at once for everyone else.

Nodes and the messenger:

- A declared node is a statement in `.claude/hg.json`, not a check. For the messenger hg checks two things: that the declaration, the workflow and the notifier are in the department's repository as this computer last saw it, and that a repository secret with the right name exists, the second only where `gh` is signed in. "Plugged in" means both. It does not mean a message arrives: only the test message shows that.
- "This session reports a tool" is the session describing its own tools. It is not stored and not verified.
- "A reading is recorded" means some session read that platform with a tool on that date. It does not mean this computer can.
- The field proposed for a platform comes from its public API documentation. A connector may present the item differently; then the source is watched by a person's statement.
- Teams: only webhooks made with the Workflows app. A workflow belongs to the person who made it and stops when that person leaves, unless someone else is added as an owner (Microsoft's own limitation). The payload was built from Microsoft's sample and not run against a tenant.
- The generic webhook sends one key, `text`. A receiver that needs another shape needs its own small adapter, which hg does not provide.
- With no messenger declared nothing is sent, and that is a green run, as a missing secret is.
- Every limit below holds for all three channels.

The messages:

- GitHub only, with Slack, Microsoft Teams or a generic JSON webhook. It runs after a push, so a change that is not published and sent is not announced.
- The channel sees only what was pushed. The morning list says that the last check recorded in the repository is N days old also when people checked that morning and did not push.
- A missing secret is a green run: the workflow then sends nothing and does not fail. `hg-tool doctor` can say that the last run did not fail, not that a message arrived. Only the test message proves delivery.
- `hg-tool doctor` sees repository secrets only. With an organization secret it warns that none was found although messages are delivered.
- Anyone who may push to the repository can change the workflow and so reach the channel's address, which lets its holder post into that one channel.
- Nothing remembers what was sent: a run started again posts again. The morning list repeats every workday while something waits.
- Two pushes close together may be announced in either order.
- A failed post fails the `hg notify` run and nothing else. GitHub mails that failure to whoever pushed, or, for the morning run, to whoever last changed the workflow file.
- GitHub may start a scheduled run late. After a force push the per-gate messages are skipped and the next morning list covers them.
- The accountable person is named by the address in the gate, on the lines about gates that wait for approval, visible to everyone in the channel. No message mentions anyone, and a channel may show the address as a mail link.
- The cleaning of titles was tested on text only, not against Slack or Teams. Whether a channel turns a bare domain name in a title into a link is not known.

Your own files:

- They exist on one computer. There is no backup and no history. A lost disk loses them; the pages made from them stay.
- On a second computer, or after a restore, a source resolves again only if the same `vault/raw/` folder is copied back by hand.
- A reference shows the kind of source and its date to everyone who can read the repository. Its 8 hex digits come from the file's content, so someone who already holds the same file can confirm that it is the one.
- A colleague cannot read your private source. They are told so, and that the page's change history shows who published it. Git history names that person, as it does for every file; hg adds no other record of who holds what.
- The scan no longer keeps contact data out of `vault/raw/`: it only counts it. A secret is still refused there, and a file with a secret stays in `intake/`.
- The check that a private file is not in git runs in `hg-tool publish check` and in CI. A file committed and pushed with plain git, for example after `git add --force` in a person's own terminal, is reported by CI after the push, when it is already on the remote.
- `git clean -x` or `git stash --all` run by a person deletes their raw files from the folder. The guard stops an agent's Bash command, not a person.
- The guards on `gates/` and `vault/raw/`, and the rules against `git add --force`, `git clean`, `git stash --all` and `git update-index`, cover the Bash tool and the file tools. The PowerShell tool has a coarser guard, which works on the text of a command. It stops a command that names `gates/` or `vault/raw/`, a read included, one that starts `hg-tool` or `bash`, and those four git commands. It does not see a path built from variables, a folder reached with `cd` first, or a script file.

Publishing:

- While a merge waits, `hg-tool publish check` refuses. A merge is finished with git, so text resolved by hand in a conflict is not checked. A merge git makes by itself during `git pull` is not checked either.
- The model's cleaning is help, never a guarantee, and the checks match patterns. Neither catches a judgment of a person written politely, a complaint or blame without a listed word, a fact that compromises someone, a name that is not on the department's list, the contents of images and PDF files, a quote put in other words, an instruction written as ordinary prose, or an instruction in a language other than Polish and English.
- The list of what was left out is written by the model that did the cutting. Nothing checks that it is complete. A file with no such list is named in the preview, without a reason: the tool cannot tell a page edited by hand from one whose list the model did not save.
- The quote check compares word-for-word runs (12 words by default, `publish.quoteWords`) with text files in `vault/raw/`, `vault/inbox/`, `vault/daily/` and `intake/` on the computer that publishes. Binary files, files over 5 MB and sources only a colleague holds are not compared; the preview gives the numbers. A person's own note copied word for word into a page is refused like any copy. A table is compared row by row, so a copied table of short rows passes.
- The word list is tracked, so everyone who can read the repository can read it. It ships empty, and with an empty list the check does nothing, as the preview says. Polish inflection needs stems with `*`, such as `zwolnien*`.
- The instruction check has false alarms and misses. Its test set has 17 planted lines, all caught, and 31 ordinary lines, none refused; 4 planted lines written as plain prose pass. A department can switch it off, and the hidden-text and quote checks too, under `publish.off`. The change is visible in git and named in every preview.
- A change to the check settings that loosens a check works from the next publication on. The publication that makes it is still checked with the stricter settings and shows the change among the control files. Nothing stops a person from publishing such a change: the department sees it in git.
- Control files (`CLAUDE.md`, `AGENTS.md`, `.claude/`, `.github/`, `vault/cleaning.md` and the others) steer every colleague's assistant. The preview shows a change to them first and says so. It does not judge the change: a hook added to `.claude/settings.json` goes out when the person says yes.
- The hidden-text check reads added lines only, so a line added inside a comment that was already published is not seen. It catches comments, invisible and format characters, line breaks a reader sees and git does not, runs of variation selectors, an element hidden by the `hidden` attribute or an inline `display:none` or `visibility:hidden`, a `<details>` block and a link definition's title. Text hidden by a class, by its colour or by a tiny font passes.
- A source file's name written without its folder is caught only while that file is on the computer that publishes. A raw file another person holds, or a file already moved out of `intake/` or the inbox, is caught only by its path.
- After a publication of chosen paths, the index, the log and the journal in git lag behind until the next full publication.
- A page that was drafted and deleted before it was published stays named, by its path, in the log line of the ingest that made it.
- A commit made by the tool names who made it by the git identity of that computer, which git does not verify.
- Sending is a separate step. A publication that was committed and not sent is invisible to everyone else; `/hg:today` counts it among the changes not published yet.
- A repository that tracks files under `vault/raw/` refuses every publication until they leave the index. `hg-tool setup` takes out the empty `.gitkeep` placeholders an earlier release made. Real raw files are left to whoever maintains the repository: `git rm -r --cached vault/raw` in their own terminal (the guards stop an agent from running it), then `/hg:publish` sends the deletion and the files stay on that computer.
- Git keeps everything. A withdrawn or corrected page stays in the history and in every clone made before. A secret that went out must be replaced.

A personal folder:

- It has no change history of a page. A source file never changes; a page can be overwritten. An earlier version
  is saved only when Claude's file tools changed the page, and it comes back only by undoing the thread entry that
  logged the change (see Threads below).
- The privacy sentence setup prints ("hg keeps everything in this folder and sends it nowhere") says what hg's
  tools do. It does not promise that the files never leave the computer, and hg does not know where the folder is
  stored: a folder under a synced folder is copied by that service, and setup says so only for the cases it can see
  by name (OneDrive, Dropbox, Google Drive, iCloud Drive). It cannot see macOS "Desktop and Documents in iCloud", a
  network drive, a virtual machine or a backup agent. What the person writes or pastes in the chat reaches the
  model provider, as in any Claude session.
- The guards stop an agent's Bash or PowerShell command, not a person in their own terminal, who can still
  commit. The PowerShell guard reads only the text of a command and misses a git call hidden in a script or an alias. Doctor reports a personal folder that has a history as an error.
- The mode is one key in a file a person can edit. Setup also writes `.gateway/personal`, kept out of git, so a
  folder whose key was changed by hand to shared is still refused by `hg-tool publish` and reported by doctor as an
  error. Deleting that file as well takes the folder past every check: no check finds a name on a page.
- `CLAUDE.local.md` is loaded by Claude Code, not by hg. hg creates it, keeps it out of git and imports it from the
  personal `CLAUDE.md`.
- The plugin's command list is the same in every folder: typing "/" shows `/hg:publish`, `/hg:gate` and `/hg:setup`
  in a personal folder too. `.gitignore` and `.gitattributes` are visible in a file manager.
- Whether a model follows the rules a tool prints mid-session (the `context` lines) as closely as those a hook
  adds rests on instructions to a model.
- Pages in a personal folder name people as the person's notes do. There is no route yet from a personal folder to
  a department: no switch and no cleaning pass. Such pages would need cleaning before any of them is shared. A
  department today starts a separate folder with `/hg:setup --shared`.
- Writes under `vault/` and `.gateway/` are not prompted, in either mode. `Edit(vault/**)` and `Edit(.gateway/**)`
  let Claude write pages, a project's `CLAUDE.md`, `vault/wiki/memory/index.md` and the working files without
  asking each time, though Claude takes the project's `CLAUDE.md` and the memory index as instructions. A personal folder still
  asks before `vault/CLAUDE.md`, `vault/schema.md` and `vault/cleaning.md` change. A page overwritten by mistake is
  not asked about, and in a personal folder only a thread entry that logged the change brings it back. The deny
  rules for `vault/raw/` and `gates/` still win.
- How many permission prompts the first session shows in the desktop app, and whether rules written into
  `.claude/settings.json` during that session apply before the app is reopened, was not checked.
- On Windows the plugin needs Git for Windows in every mode: the hooks and `hg-tool` run in its bash. Without git
  (macOS) a personal folder works, but the ignore rules that keep the source files out of git are not proved.
- A second folder set up on the same computer is asked about once. hg does not merge two places for notes.
- Nothing reminds the person. hg acts only when they write in the folder: the next day starts with "co mam dziś"
  or the file `DASHBOARD.md`.
- A secret is cut from a pasted note by pattern before the note is stored; a secret in an unknown format stays in
  the source. The pasted text has already reached the model provider by then.
- A file kept from outside hg's folders is copied; the original stays where it was and hg does not follow it.
- Office files, PDFs, images and files over 1 MB get a page with a short description only. Text files that are not
  `.md` or `.txt`, or not UTF-8, are kept as they are, with no title stored in them.
- A link no tool of the session can read is kept as an address. Nothing watches it yet. A link with `@` is not
  stored as a link.
- The page comes after the confirmation and can take minutes. A page that was not written shows as "no page yet"
  until the person asks to finish what was kept.
- Which command the librarian types, and which cleaning rules it applies, rest on instructions to a model.

Threads, who did what:

- `--by person` is a declaration, as `via` is on a gate. In an hg folder the settings template allows every
  `hg-tool` command but `hg-tool thread scope`, which asks first, so an undo runs with no prompt on the model's
  word. A folder set up before this rule gets it from `/hg:setup --update`; until then a change of what is recorded
  runs with no prompt too.
- When a command knows no session of its own (no `CLAUDE_CODE_SESSION_ID` or `HG_SESSION_ID`, as in a PowerShell
  tool command), `--session` on `attach` and `log` counts as its own session. An agent there can attach or log for
  another session without `--by person`.
- A field counts as set by a person when the newest entry that changed it is a person's. The entry that creates a
  thread changes no field, so values given in `new --by person`, or on a card a person made by hand, are not
  protected: an agent's `stage now` on a card the person created at stage `later` succeeds.
- A difference on disk is taken as the person's hand edit. An edit by another program, or by a session in another
  folder (where hg's guards do not run), is logged as a hand edit too.
- A card file renamed by hand is a new thread and its old log is left behind. A log edited by hand is not noticed.

Threads, what is recorded:

- Whether a person is there is read from `CLAUDE_CODE_ENTRYPOINT` and `CLAUDE_CODE_SESSION_ATTENDED`, and a
  command finds its session through `CLAUDE_CODE_SESSION_ID`. Claude Code does not document any of the three. The
  conversation file then decides what kind of session it was.
- The conversation file's format is internal to Claude Code and changes between versions. It is read defensively:
  a changed shape means missing counters or titles, not an error. Claude Code deletes these files after 30 days by
  default, which is why the log keeps one-sentence summaries and `start` lists only the conversations still here.
- Nothing depends on SessionEnd, which has 1.5 seconds for all hooks and is not known to fire when a window is
  killed. A session with no activity for 12 hours is ended by the sweep at a later Stop.
- Outside an hg folder the files a session changed are read from its conversation file at Stop, at most every 10
  minutes, so the record lags behind. Claude Code asks before each `hg-tool thread` call there until the person adds
  the allow rule that `scope link` prints; hg writes no settings file.
- A folder beside a never or left-out folder (a worktree, a copy) is covered only when the line ends in `*`.
- `never` covers the sessions started in that folder and the names of files in it. A session started elsewhere
  that wrote a file there with Claude's file tools keeps no title and is listed nowhere. What a session started
  elsewhere read or ran there (Read, Bash) is not seen, so its title may still be about that folder. Putting a
  folder on the list later deletes its session records; entries that threads already hold stay.
- `scope never` refuses a folder that is not on the disk, because no command takes a never line off. `exclude`,
  `link` and `all --exclude` take one with a warning.
- A session that was already open when its folder became recorded is recorded from its next start or resume.
- In a folder that is not recorded (left out, or never linked) the write commands of `hg-tool thread` need
  `--by person`, and a new thread does not name that folder. An hg folder that is itself left out or never recorded
  saves no earlier versions of pages and gets no thread rule.
- A resumed or forked session's conversation file starts with a copy of the earlier session's lines. They keep the
  earlier session's id and are counted only in that session's record.
- Outside an hg folder, folder names are matched in bash. On Windows and macOS the match ignores case under a
  UTF-8 locale (set to `C.UTF-8` for that match when the hook's locale is not UTF-8), so a name with a non-ASCII
  capital letter also matches. On a Linux disk, which tells case apart, case counts.
- The once in 10 minutes limit for a Stop outside an hg folder is checked in bash 4.2 or later. The `/bin/bash` of
  macOS is 3.2, so there every Stop in a recorded folder starts Python, which then reads the conversation file at
  most every `threads.usageEveryMinutes`.
- A session's own event file is appended to without the lock. On Windows two processes that append in the same
  instant can lose one line. The effect is one missing record of a write or of a thread entry; a session that lost
  its thread line shows in the queue until it is dismissed or attached again. The same holds for the index of
  earlier versions while the daily cleanup rewrites it: a line lost there makes the undo of that entry refuse,
  although the saved copy is still on the disk.
- In an hg folder, a page changed through the Bash tool is noticed by its modification time. With two sessions
  open at once that is a guess.
- The scanner gained `vault/threads/` as a private folder, so an existing shared folder gets doctor's warning that
  `.github/hg/scan.py` differs until someone runs `/hg:setup --update` there.
- `hg-tool session-start` reads the hook's payload from stdin. Run by hand from a shell whose stdin stays open, it
  waits for input until that stdin is closed (`</dev/null`).
- A second window waits up to 5 seconds for a command in the first. After that the command is refused as busy and
  `/hg:thread` runs it once more.

Threads, undo:

- Earlier versions are saved only for pages under `vault/wiki/` and `vault/projects/` changed with Claude's file
  tools in an hg folder, at most 1 MiB each, from this plugin version on. An edit through the Bash or PowerShell
  tool, an edit outside Claude Code and a page changed before the update are not saved. In a shared folder git
  still has the committed versions.
- An earlier version is a full copy of the page. It is kept 90 days (`threads.historyDays`) when no entry names it,
  and with no end date when one does, until `hg-tool thread forget <page> --by person` removes it. The cleanup
  also keeps copies younger than an hour.
- After `forget`, undoing an entry of that page is refused, even when the same bytes are kept for another page.
- A page comes back only through an entry logged with `--made`. Every attempt to write a page keeps its own saved
  version, a failed or refused one included, so an undo goes back to the page as it was before the first attempt
  the entry covers.
- Undo does not wait for the librarian, so `/hg:thread` does not run it while the librarian works. A restore
  brings back the whole page, also what another session changed in between; the conflict question says so first.
  `last_verified`, the generated index and a gate that reopened follow from the page change and are not reversed
  on their own.

Scanner (`hg-tool scan`):

- It matches patterns: known token formats, values assigned to names like `password`, email addresses, phone numbers, IBANs and long runs of digits. A secret in an unknown format passes. A company can add its own under `scan.patterns`.
- It does not find names of people. HR data, statistics per person, signed documents and recordings with names are left to the agent when it reads a source, and that check is not deterministic.
- It does not read the contents of binary files such as PDFs and images. They are listed as not read and do not change the exit code. Office and design files are recognised by extension only.
- The publish check before a commit, which runs the scanner, is a rule given to the agent at session start, and no git hook runs it. The workflow in the department's repository runs on GitHub on push and pull request, so it reports a finding after the content has reached the remote.

## Tests

You need bash, git and Python 3.9 or newer. The full run takes several minutes. `claude plugin validate` is included when `claude` is on the path.

```
bash tests/run-all.sh
bash tests/run-all.sh gates      # only tests whose path contains "gates"
bash tests/run-all.sh --verbose  # print each test's output
```

`tests/gates/test-gate-sources.sh` covers outside sources on a gate: the list, the recorded checks, approval, status and the Bash guard's rule for a mark.

`tests/raw/test-raw-ref.sh` covers source references: how one is computed, finding the file again, what a reader is told on this computer and on a colleague's, which sources pages cite, and the one definition of the private folders.

`tests/notify/test-notify.sh` covers the messenger: which gates started to wait in a push, the morning list, the templates and their cleaning, the three channels and their payloads, the secret, the copies CI uses and the workflow. It never touches the network.

`tests/nodes/test-nodes.sh` covers `hg-tool nodes`: the five nodes and their states, declaring them, what the department's repository holds (a bare remote in a temp folder), the secret through a stub of `gh`, recorded readings, the platform table and `watch`. It never touches the network.

`tests/solo/test-solo-mode.sh` covers a personal folder: the mode, `hg-tool setup --personal` and its refusals, the session rules, what each surface shows there, the word list, the paths with no git, the guard, and the two allow rules with the deny rules still in force.

`tests/solo/test-solo-keep.sh` covers `hg-tool keep`: the three kinds of file, a secret cut from a note and a file with one refused, links, other files, `--status`, `--list` and its cache, `--rule`, the kept section of `today-data` and `DASHBOARD.md`, the word list, and the split of the cleaning rules.

`tests/threads/` covers threads: the shared module, the write commands and recognition, the session record and the usage counters, the edges of what is recorded (path forms, never folders, resumed sessions), the read commands and `start`, earlier versions of pages and undo, the surfaces and skills, and one scenario through the real hooks and commands from a session start to an undone page (`test-thread-e2e.sh`).

`tests/publish/test-publish.sh` covers `hg-tool publish`: staging, the bundle and its id, every check and the settings they read, the preview word for word, left-out reports, the commit and its message, withdrawing a page, the rule copied into the skills, and the stated limit that nothing blocks `git commit`.

`.github/workflows/tests.yml` runs the same suites on `windows-latest` and `macos-latest`.

## License

MIT. See [LICENSE](LICENSE).
