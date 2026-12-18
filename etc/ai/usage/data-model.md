# Data model

How the usage database is stored, which tables it has, how each one is written, and how the schema
changes over time.

## Storage

- **Database**: `~/.local/share/ai-usage/usage.db`. It sits beside `~/.local/share/ai-audit/`, the
  log directory written by `etc/ai/hooks/audit-shell-commands.sh`, and follows the same convention.
  Set `USAGE_DB_DIR` to move it.
- **Schema**: `schema.sql` holds the current schema. Migrations bring older databases up to it (see
  Schema migrations below).

### Table write rules

- **`sessions` and `subagent_tasks` are upserted, not appended.** Claude Code's `statusLine` and
  `subagentStatusLine` report cumulative totals on every firing, not per-turn deltas. Each row is a
  snapshot that the next firing overwrites. Rows are keyed by identity: `(tool, session_id)` for
  sessions, and `(tool, parent_session_id, task_id)` for subagents.
- **`otel_api_requests` and `otel_subagent_completed` are upserted from the OTel log.** They are
  keyed by `request_id` and by `(session_id, agent_id)`. `otel-ingest.sh` is the only writer. See
  [capture.md](./capture.md).
- **`cost_snapshots` and `rate_limit_snapshots` are append-only.** `compaction_events` rows are
  appended, and the resolver later fills their `real_*` columns. An upsert would overwrite the
  history they exist to keep. See [cost-trajectory.md](./cost-trajectory.md) and
  [compaction.md](./compaction.md).
- **Tool-specific columns are nullable.** Columns such as `total_cost_usd` and `credits` hold values
  for some tools only. Other tools leave them NULL.

## Cost units

`total_cost_usd` is Claude Code's figure at API rates. On a claude.ai subscription machine it is an
API-equivalent estimate, not money spent. The subscription bills a flat fee. The plan's real limit
shows as the 5-hour and 7-day percentages in `rate_limit_snapshots`. Read dollar totals from such a
machine as relative weight, not as a bill.

## Pricing

`pricing.json` maps each model to its rates in USD per million tokens. It prices subagent cost and
drives the session estimator's cross-check. Its `_comment` field records when the prices were
verified against the provider's pricing page. Re-verify before trusting older entries, because
prices change.

Claude Code reports the main session's cost itself, so the main session needs no repricing. Subagent
cost is priced from the subagent's own transcript. The rules are in
[cost-estimation.md](./cost-estimation.md).

## Schema migrations

`PRAGMA user_version` holds the schema version. `migrations/NNNN-<slug>.sql` takes a database from
version `NNNN - 1` to version `NNNN`. `usage_db_init` in `lib.sh` runs on every status line render.
It reads the version once, and returns at once when the database is current. Otherwise:

- **A new database** gets `schema.sql`, which always holds the newest schema. It jumps straight to
  the newest version.
- **A database from before versioning** (version 0 with tables) is adopted as version 1 by
  `migrations/0001-baseline.sql`, plus any `compaction_events` columns it lacks. The baseline is
  frozen. Never edit it. Adopting from `schema.sql` instead would give the database a newer shape
  that later migrations collide with.
- **An older database** runs each later migration in order. Each migration and its version bump
  share one `BEGIN IMMEDIATE` transaction, guarded on the starting version. A failure rolls back and
  leaves the version unchanged. When several sessions race, exactly one applies the migration. The
  others see the new version and succeed.
- **A database newer than the checkout's migrations** is left alone.

To change the schema, edit `schema.sql` and add the next numbered migration. That migration brings
an existing database to the same shape. Make both changes in one commit. `test/test-migrations.sh`,
a pre-commit hook, checks that a new database and a migrated one end up with the same columns.

Rules for a migration file:

- **No transaction control or dot-commands.** Do not use `BEGIN`, `COMMIT`, `PRAGMA journal_mode`,
  or `.` commands. The runner wraps the file in its own transaction, and these would break that
  wrapping.
- **Keep it fast.** Other writers wait up to the 5-second busy timeout (`USAGE_DB_BUSY_TIMEOUT_MS`)
  before failing. Status line scripts wait only 200 ms. They then skip that firing's capture, so a
  render never stalls. A slow migration therefore loses snapshots as well. Run a rebuild of a large
  table, such as `cost_snapshots`, as an explicit one-off command, not as a migration.
- **Name every column.** `ALTER TABLE ... ADD COLUMN` appends, so a migrated database's column order
  can differ from a new one's. Every `INSERT` names its columns, and new ones must too.

The live database follows whatever checkout the status line runs from. Checking out a branch that
adds a migration upgrades `usage.db` on the next render. Switching back leaves the database at the
newer version, which older code ignores. Migrations only add, so rolling back means undoing the
migration's change by hand, then setting `PRAGMA user_version` to the earlier number.

`0002-subagent-name-from-description.sql` is the exception. It rewrites `subagent_tasks.name` in
place, so there is nothing to drop. The old activity label survives in each row's `raw_json`
(`tasks[].label`). A row whose `raw_json` holds no text description keeps its old name. So `name`
can still hold an activity label on rows written before the writer changed. An older checkout's
writer puts labels back into `name` on every firing, and nothing re-runs the backfill.

## Schema design choice

The schema uses nullable, typed columns plus a `raw_json` escape hatch. An entity-attribute-value
(generic metric) schema was considered and rejected. Typed columns are simpler to query at this
scale, with two known tools. Adding a column later is a one-statement migration, not a rewrite.
