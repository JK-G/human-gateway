---
type: schema
title: Wiki schema (constitution)
version: 1.0
---

# Wiki schema: the single source of truth

Every agent, validator, linter and index generator reads this file. One wiki under `vault/wiki/`,
organized by **type**; the owning project is a frontmatter value, never a folder.

- Machine contract: the `kit:type-registry` block below, parsed only by `.claude/tools/kit_registry.py`.
  Never hand-mirror it into another file (validators, the index generator and docs import or link it).
- Paths in frontmatter (`sources`, `derived_from`, `superseded_by`) are relative to the vault root, for example
  `wiki/concepts/acme-notes--offline-sync.md`.
- A raw file is a person's own file and stays on their computer, outside git. No tracked file names one: a page
  cites it by its source reference, `src:<kind>:<YYYY-MM-DD>:<8 hex digits>` (`hg-tool raw-ref <path>` prints
  it), for example `src:meetings:2026-01-15:3fa94c1e`. A page body never names a file in `raw/`, `inbox/` or
  `intake/`.

## Universal frontmatter

| Key | Values | Meaning |
|---|---|---|
| `type` | a registry type | Page type. Decides the folder and the required keys and sections. |
| `project` | a slug from kit.conf `PROJECTS`, or `cross` | Owning project. `cross` = spans projects. |
| `temporal` | `living` \| `snapshot` | `living` = current truth, refreshed when stale. `snapshot` = frozen record, never auto-edited or auto-deleted. |
| `status` | `active` \| `superseded` \| `retracted` | Lifecycle. Autonomous cleanup only ever sets `superseded`. |
| `last_verified` | `YYYY-MM-DD` | When a human or agent last confirmed the page is current. Drives staleness. |
| `sources` | `[entry, ...]` | Provenance. Each entry is a source reference (`src:...`), a wiki page (`wiki/<...>.md`) or a journal day (`journal/YYYY-MM-DD.md`). Empty only for hand-written pages. |
| `aliases` | `[string, ...]` | Other names for the subject (synonyms, abbreviations, other-language forms). Entity resolution. |
| `summary` | one sentence | Required by every default type. Used by the index generator and `/wiki-query`. |
| `canonical_for` | `[fact-slug, ...]` (optional) | Fact-slugs this page owns. Other pages link or transclude, never restate. |
| `tags` | `[kebab-case, ...]` (optional) | Discovery tags from `wiki/TAGS.md`. Soft-enforced (lint INFO). |
| `derived_from` | `[entry, ...]` (optional) | Set on pages filed back from a `/wiki-query` answer: the pages the answer was built from. Same entries as `sources`. |
| `superseded_by` | entry (optional) | Set together with `status: superseded`: the page or source that replaced this one. Same entries as `sources`. |

Rules: do not invent keys. A key not in this table or in the type's `required` list is a validator WARN.
The slug is the filename stem; there is no `slug:` key.

## Type registry

```yaml
# kit:type-registry
# Parsed by .claude/tools/kit_registry.py. Edit here only; validators and the index generator import it.
# dir is relative to the vault root. stale_days: 0 = never stale.
universal_required: [type, project, temporal, status, last_verified, sources, aliases]
types:
  concept:
    dir: wiki/concepts
    required: [summary]
    sections: [Definition, Related]
    stale_days: 180
  entity:
    dir: wiki/entities
    required: [summary, kind]
    sections: [Overview, Related]
    stale_days: 180
  decision:
    dir: wiki/decisions
    required: [summary, decided]
    sections: [Context, Options, Decision, Consequences, Review date]
    stale_days: 365
  source-summary:
    dir: wiki/sources
    required: [summary, source_raw, extraction]
    sections: []
    stale_days: 0
  research:
    dir: wiki/research
    required: [summary]
    sections: [Finding, Evidence]
    stale_days: 90
  memory:
    dir: wiki/memory
    required: [summary]
    sections: [Memory]
    stale_days: 180
  # Optional add-ons. Uncomment to enable, then add a folder and an ingest-map row.
  # hypothesis:
  #   dir: wiki/hypotheses
  #   required: [summary, test_status]
  #   sections: [Hypothesis, Test, Status]
  #   stale_days: 90
  # open-question:
  #   dir: wiki/questions
  #   required: [summary]
  #   sections: [Question, Why it matters, Leads]
  #   stale_days: 90
  # glossary-term:
  #   dir: wiki/glossary
  #   required: [summary]
  #   sections: [Definition]
  #   stale_days: 365
```

### Type notes

| Type | Use it for | Default `temporal` | Type-specific keys |
|---|---|---|---|
| `concept` | An idea, feature, mechanism, policy or pattern. The workhorse type. | living | none |
| `entity` | A named thing: competitor, organization, tool, team role, segment. People appear by role only. | living | `kind`: `organization`, `competitor`, `tool`, `role`, `segment`, `other` |
| `decision` | One decision with context, options, rationale and a review date. | **snapshot** | `decided`: `YYYY-MM-DD` |
| `source-summary` | A summary per raw source, and also the page for a summary of an outside link. A stub for a binary or large source. | snapshot | `source_raw` (a source reference), `extraction`: `unextracted`, `partial`, `extracted`, `obsolete`; optional `source_url` (one `http(s)` link), `extracted_to: []` |
| `research` | A discrete finding with evidence (analysis, benchmark, survey result). | living | none |
| `memory` | A durable workspace fact, convention or decision every session should know. | living | none |

- A decision is a snapshot by default: when a later decision replaces it, set `status: superseded` and
  `superseded_by`, and never rewrite its body.
- `extraction` is deliberately separate from `status` (lifecycle). Overloading `status` with extraction
  state broke the lifecycle enum in the source workspace.
- `source-summary` has no required sections: it is a stub by design. `stale_days: 0` because a summary
  of a frozen source cannot go stale.
- `memory` pages are indexed one line each in `wiki/memory/index.md` (see [docs/MEMORY.md](../docs/MEMORY.md)).

## Slug rules

- The filename stem is the slug. English kebab-case: `^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$`, at most 80 chars.
- Project-scoped pages: `<project>--<slug>` (for example `acme-notes--offline-sync`).
- Cross-project pages: `cross--<slug>`.
- Shipped fictional examples: `example--<slug>` (removed by `scripts/init.sh --remove-examples`).
- Decisions and dated sources lead with the date: `<project>--YYYY-MM-DD-<slug>`.
- Collisions are allowed across types, never within one type folder. Link by slug: `[[acme-notes--offline-sync]]`.

## Ingest map

`raw/` is partitioned per project: `raw/<project>/{meetings,interviews,sources,snapshots}/`.
A change plan that proposes a page type outside its source's row is rejected and logged as
`rejected_ingest_scope`. The paths in this map are local to the machine that holds the source.

| Raw source type | Path glob | May create or update |
|---|---|---|
| `meeting` | `raw/<p>/meetings/*.md` | `concept`, `entity`, `decision`, `research`, `source-summary` |
| `interview` | `raw/<p>/interviews/*.md` | `concept`, `entity`, `research`, `source-summary` |
| `snapshot` | `raw/<p>/snapshots/*.md` | `entity`, `research`, `concept` |
| `source` | `raw/<p>/sources/*` | `source-summary` first; then `concept`, `entity`, `research`, `decision` by extraction |
| `journal` | `journal/YYYY-MM-DD.md` | `memory` only (heartbeat distillation) |
| `inbox` | `inbox/*.md` | nothing directly: classify as one of the rows above, `git mv` into `raw/<p>/...`, then ingest |
| `query` | a `/wiki-query` answer | `concept`, `research` (requires `derived_from`) |

Not raw sources, and never ingested: `projects/<p>/PRD.md`, `planning/`, `digests/`, `daily/`.
The wiki links TO a PRD; it never restates or supersedes it.

### Binary, large and PII-bearing sources

- Binary (pdf, docx, xlsx, images) or over ~1 MB: create a `source-summary` stub only, with
  `extraction: unextracted`. Extraction into typed pages is a later, explicit step.
- Raw frontmatter `pii: true` (contracts, customer exports, legal text with personal data): the stub stays
  `unextracted` for good. Names of people alone do not force a stub: the page writes people as roles and leaves
  out their contact details. Raw files never enter git.

## Atomicity

Checked by `.claude/tools/lint-atomicity.sh` (deterministic, no LLM). Body size excludes frontmatter
and transclusion lines (`![[page#section]]`).

| Finding | Trigger | Level |
|---|---|---|
| `split_hint` | body over 200 lines | INFO |
| `split_candidate` | body over 400 lines, or 3+ H2 sections each over 80 lines | WARN |
| `duplicate_canonical` | the same fact-slug in `canonical_for` of 2+ pages | ERROR |
| `uncanonical_restate` | a page matches a fact pattern from `wiki/aliases-seed.yml` without linking the canonical page | WARN |

Structured facts (tables, prices, KPIs, limits) live on one canonical page and are referenced with
`![[page#section]]` or `[[page]]`. Fact-slug format: same regex as page slugs, at most 60 chars.
Split oversized pages with `/wiki-dedup`.

## Cleanup triage

Three tiers. The guiding rule: **supersession with evidence is autonomous; suspicion without evidence goes
to a human.** This keeps the human queue small.

1. **Autonomous.** New information supersedes a `living` fact **and has a citable source**: set the old page
   `status: superseded` with `superseded_by`, fix links, merge exact duplicates, log `supersede` or
   `dedup`. Git-reversible, and listed in the next digest so autonomy never becomes a blind spot.
2. **Human queue.** Only an unresolvable contradiction, or a `living` page past `stale_days` with no
   superseding source. Log `conflict` with `status: queued`. Ask one low-effort question
   ("still true?"), not an essay.
3. **Never auto-touch.** `snapshot` pages, PII stubs, `PRD.md`, `planning/`, `daily/`, `journal/`, `raw/`.

## Optional bilingual policy

Off by default. Set in `.claude/kit.conf`:

| Setting | Default | Effect |
|---|---|---|
| `INFRA_LANGUAGE` | `en` | Language of schema, commands, agent prompts, routines. Keep `en` for shareability. |
| `CONTENT_LANGUAGE` | `en` | Language of page bodies. With a second language, bodies keep the source's language (no auto-translation). |

Always English regardless of settings: frontmatter keys, controlled values, slugs, tags, log ops.
With a second content language, `aliases` carry both languages plus diacritic-stripped forms.

## Log schema

`vault/log.jsonl` (kit.conf `LOG_FILE`) is the append-only machine log of wiki and routine operations.
Write it only through `.claude/tools/log-append.sh`, never by hand. One JSON object per line:

```json
{"ts":"2026-01-20T09:12:00Z","op":"ingest","agent":"wiki-librarian","project":"acme-notes","inputs":["src:meetings:2026-01-15:3fa94c1e"],"outputs":["wiki/decisions/acme-notes--2026-01-20-local-first.md"],"status":"applied","note":""}
```

`status`: `applied`, `queued`, `skipped`, `failed`, `blocked`. `project` defaults to `cross`.

### Op vocabulary (fixed)

| Op | Meaning |
|---|---|
| `ingest` | Source turned into page changes. |
| `rejected_ingest_scope` | Change plan proposed a page type outside the ingest map. |
| `lint` | Lint run (summary in `note`). Also used for vocabulary changes, e.g. `note: "tag_added: offline"`. |
| `query` | `/wiki-query` answered a question. |
| `file_back` | A query answer was filed back as a page. |
| `dedup` | Duplicate merged or a monolith split. |
| `memory_distill` | Journal entries distilled into memory pages. |
| `supersede` | A living fact was marked superseded (autonomous tier). |
| `archive` | A page or transient file was archived. |
| `gc` | Transient feedstock deleted after extraction. |
| `conflict` | Unresolvable contradiction or ambiguous entity, queued for a human. |
| `heartbeat` | Heartbeat run that did real work (empty runs do not log). |
| `routine_run` / `routine_failed` | A routine finished, or failed. |
| `playbook_run` | The playbook executor processed tasks. |
| `task_create` / `task_done` / `task_blocked` | Playbook or tracker task lifecycle. |
| `notify` | A notification was sent through the notify adapter. |
| `init` | Workspace or project scaffolded. |
| `gate_new` | A gate was created. No names of people. |
| `gate_approve` | A gate was approved. `note` holds `via` and the inputs that changed since the last approval. No names of people. |
| `gate_new` | A gate was created. No names of people. |
| `gate_approve` | A gate was approved. `note` holds `via` and the inputs that changed since the last approval. No names of people. |
| `retract` | An undo marked a page `status: retracted`. The page stays where it is. |
| `restore` | An undo put a page back as it was before a change. |

A new op is a schema change: edit this table and `log-append.sh` together.

### Rotation

`log-append.sh` rotates the file when it exceeds `LOG_ROTATE_BYTES` (default 512000): the current file
moves to `vault/log/YYYY.jsonl`, or `YYYY-N.jsonl` if that name exists, and a fresh `log.jsonl` starts.
Readers that need history glob `vault/log/*.jsonl` plus `vault/log.jsonl`.

The **journal** (`vault/journal/YYYY-MM-DD.md`) is a separate, human-readable capture of touched paths per
session. It is feedstock for `memory_distill`, not part of the machine log.
