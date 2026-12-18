# How data gets in

How each tool's usage data reaches the database, and what is not captured.

## Claude Code: the status line, not hooks

Claude Code's status line feeds the database. Hooks do not. Hook payloads carry no token or cost
data. This was confirmed in `anthropics/claude-code#91767`, an open, unaddressed feature request.
The one exception is compaction, which uses hooks (see [compaction.md](./compaction.md)).

Both status line scripts read a JSON payload on stdin and write to the database as a side effect.
They are wired in `etc/claude-code/settings.json` under `statusLine` and `subagentStatusLine`. The
Claude Code status line docs are at <https://code.claude.com/docs/en/statusline>.

### Main session: `claude-statusline.sh`

The script prints the status line text: model, usage, context, and effort. It upserts the `sessions`
row and appends a `cost_snapshots` row (see [cost-trajectory.md](./cost-trajectory.md)).

- **Usage segment.** On a claude.ai subscription, it shows the 5-hour and 7-day rate-limit
  percentages, with time to reset. On other accounts, it shows session cost.
- **Enterprise usage segment.** On Enterprise, a segment such as `usage 27% (15d 12h) -21` follows
  the cost. It reads the `extra_usage` block of the usage cache in `~/.claude.json`.
  `CLAUDE_CONFIG_DIR` overrides that location. The cache refreshes when `/usage` runs, not on every
  turn, so the figure can lag real spend. The segment is hidden when the cache predates the current
  month. The cache holds no reset date, so the window is assumed to be the calendar month in
  America/Chicago, starting on the 1st. Check that against the reset date in the `/usage` panel.
  Anthropic does not document the cache's fields. The segment disappears rather than breaking the
  line if they change.
- **Seven-day pace.** The 7-day segment ends with a pace delta. The delta is the points its usage
  sits above (`+`) or below (`-`) an even burn across the fixed 7-day window. For example:
  `7d 12% (6d 5h) +1`. The segment turns yellow at +10, red at +20, and green at -15 or lower, which
  means room to use more before the reset. `test/test-statusline.sh` covers the rendering.
- **Context segment.** It shows Claude Code's `used_percentage`, then the context token count
  rounded to the nearest thousand, for example `72% ctx (288K)`. The count is omitted when the
  payload reports no tokens or zero. Since Claude Code 2.1.336, the percentage is a share of the
  auto-compact window when auto-compact is on. Otherwise it is a share of the model's context
  window.

### Subagents: `claude-subagent-statusline.sh`

This script prints nothing. Claude Code therefore keeps its default subagent-row rendering. Its only
job is the `subagent_tasks` upsert. The `name` column holds the launch description from the
payload's `description` field. It does not hold `label`, which tracks the subagent's live activity.
A firing without a description leaves the stored name alone.

A subagent payload carries only a combined `tokenCount`, which cannot be split into input and output
tokens. So `subagent_tasks.estimated_cost_usd` is priced from the subagent's own transcript by
`usage_transcript_cost` in `lib.sh`. The pricing rules are in
[cost-estimation.md](./cost-estimation.md#method).

The stored cost never decreases. A later firing that cannot read the transcript, or reads fewer
records than an earlier one, leaves the higher value in place. The figure therefore does not depend
on which firing lands after the subagent's final transcript record. The cost stays NULL while the
transcript is missing, when any request is unpriced, or when an iteration has an unknown type.

Tests: `test/test-subagent-cost.sh`.

### Repricing subagent rows: `backfill-subagent-cost.sh`

The script reprices every `subagent_tasks` row from its own transcript. It is a dry run by default.
It prints the before and after value for each row.

`--apply` backs up the database first. It refuses to run if that backup path already exists.

A row whose transcript is missing or not fully priceable keeps its stored value. Transcripts expire
after `cleanupPeriodDays`, and an expired transcript says nothing about whether the stored figure is
right. Pass `--clear-unpriceable` to set those rows to NULL instead. Use it on a database that may
still hold figures from the superseded blended-rate estimator.

```bash
./backfill-subagent-cost.sh           # review
./backfill-subagent-cost.sh --apply
```

The script is idempotent. It waits up to 5 seconds for a lock held by a status line write. If the
lock outlasts that wait, `--apply` fails with nothing written, and a re-run is safe.

### OpenTelemetry: `otel-ingest.sh`

Claude Code also exports OpenTelemetry events. Each API call carries its reported `cost_usd`, and
each finished subagent carries its token total and duration. The collector
(`etc/otel/collector.yaml`, run by a LaunchAgent) writes them to
`~/.local/share/ai-usage/otel/logs.jsonl`. `otel-ingest.sh` reads that file every five minutes and
upserts the Claude Code records into two shadow tables:

- `otel_api_requests`, keyed by `request_id`. One row per API call. `agent_id` is set for calls made
  inside a subagent.
- `otel_subagent_completed`, keyed by `(session_id, agent_id)`. One row per finished subagent.

The ingest reads only complete lines. It saves its byte offset after each committed batch, so a
crash replays the batch, and the upserts make the replay harmless. It writes only these two tables.
It does not touch `sessions` or `subagent_tasks`.

The tables hold data from `SUBAGENT_OTEL_BOUNDARY` on (`lib.sh`, 2026-12-18 18:08 UTC, which is
12:08 local). Earlier rows are partial, so reports read them only for launches that start at or
after the boundary. See
[reports.md](./reports.md#subagent-launches-two-sources-split-at-the-boundary).

Tests: `test/test-otel-ingest.sh` and `test/test-otel-launchd.sh`.

## Kiro CLI is not captured

Kiro CLI cannot be captured locally. The gap is on Kiro's side, not something this repo can design
around.

This was verified by registering a temporary probe agent and inspecting the raw JSON each hook
received. Kiro's hooks (`agentSpawn`, `preToolUse`, `postToolUse`, `userPromptSubmit`, `stop`) carry
no token, credit, model, or cost data. Each payload holds only `hook_event_name`, `cwd`,
`session_id`, and event-specific text fields, even on `stop`.

Kiro also has no local usage file and no CLI command for usage. `kiro-cli --help-all` lists none.
`~/.kiro/sessions/dashboard-search.db` is an FTS5 search index over session titles and prompts, not
usage data. The only usage data lives in Kiro's cloud, in an admin-only enterprise dashboard.

If Kiro exposes usage later, through a usage command, a hook payload field, or a local file, the
schema already has a slot. Use `tool = 'kiro-cli'` rows, with `credits` populated and the token and
cost columns NULL, mirroring how `sessions` already tolerates per-tool nulls. That needs only a new
`kiro-*.sh` ingestion script. Don't re-run the hook probe or re-derive this from scratch. Check this
section first.
