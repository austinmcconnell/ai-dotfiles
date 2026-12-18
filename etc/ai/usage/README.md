# AI usage and cost tracking

Local, durable tracking of token usage and estimated $ cost across AI coding tools, stored outside
engram in a SQLite database that is not committed to git. Tool-agnostic by design, but only Claude
Code is wired up today.

## Rules to keep in mind

- **Sum `sessions.total_cost_usd` alone.** Claude Code's figure already includes subagent spend.
  Adding a subagent launch cost, from `subagent_tasks` or the OTel tables, counts that spend twice.
  See [reports.md](./reports.md).
- **Subscription dollars are an estimate, not spend.** On a claude.ai subscription, the dollar
  figures are API-equivalent. The plan's real limit shows as the 5-hour and 7-day percentages. See
  [data-model.md](./data-model.md).
- **Schema changes ship in one commit.** Edit `schema.sql` and add the next numbered migration
  together. See [data-model.md](./data-model.md).

## Commands

Canned reports come from `bin/ai-usage`, which is on `PATH`:

| Command                  | Output                                                  |
| ------------------------ | ------------------------------------------------------- |
| `ai-usage --summary`     | Totals by tool: sessions and cost                       |
| `ai-usage --by-model`    | Cost and sessions by main-session model                 |
| `ai-usage --by-effort`   | Cost and sessions by model, then effort level           |
| `ai-usage --subagents`   | Subagent launches by agent type, and the costliest ones |
| `ai-usage --rate-limits` | Current 5-hour and 7-day rate-limit usage               |
| `ai-usage --html`        | Static HTML report; `--no-open` only prints the path    |

Maintenance commands, all run from this directory:

| Command                                             | Purpose                                                            |
| --------------------------------------------------- | ------------------------------------------------------------------ |
| `./backfill-subagent-cost.sh [--apply]`             | Reprices subagent rows from their transcripts. Dry run by default. |
| `./resolve-compaction-boundaries.sh [--apply] [id]` | Fills exact compaction token counts. Dry run by default.           |
| `./estimate-session-cost.sh <session_id-or-prefix>` | Cross-checks one session's cost against its snapshots.             |

## Files and tests

Test paths are relative to this directory. Each test runs as a pre-commit hook when its inputs
change.

| File                                     | Purpose                                                                 | Test                                 |
| ---------------------------------------- | ----------------------------------------------------------------------- | ------------------------------------ |
| `claude-statusline.sh`                   | Main-session status line. Upserts `sessions`, appends `cost_snapshots`. | `test/test-statusline.sh`            |
| `claude-subagent-statusline.sh`          | Upserts `subagent_tasks`. Prints nothing.                               | `test/test-subagent-cost.sh`         |
| `backfill-subagent-cost.sh`              | Reprices subagent rows.                                                 | `test/test-subagent-cost.sh`         |
| `resolve-compaction-boundaries.sh`       | Fills exact compaction columns from transcripts.                        | `test/test-resolve-compaction.sh`    |
| `estimate-session-cost.sh`               | Session cost cross-check.                                               | `test/test-estimate-session-cost.sh` |
| `lib.sh`                                 | Shared functions: database access, migrations, pricing, pace.           | Covered by the tests above           |
| `schema.sql`                             | Schema for a new database. Migrated databases must match it.            | `test/test-migrations.sh`            |
| `migrations/`                            | Numbered upgrades for existing databases, by `PRAGMA user_version`.     | `test/test-migrations.sh`            |
| `report.sh`                              | Builds the `--html` report.                                             | `test/test-ai-usage.sh`              |
| `report.jq`                              | jq program that shapes the `--html` report data.                        | `test/test-ai-usage.sh`              |
| `report.html.tmpl`                       | HTML template for the `--html` report.                                  | `test/test-ai-usage.sh`              |
| `pricing.json`                           | Model rates in USD per million tokens.                                  | `test/test-subagent-cost.sh`         |
| `../hooks/log-compaction-event.sh`       | Hook for `PreCompact` and `PostCompact`.                                | `test/test-compaction-hook.sh`       |
| `../hooks/suggest-context-checkpoint.sh` | Checkpoint nudge before auto-compaction.                                | None                                 |
| `test/test-migrations.sh`                | Checks that new and migrated databases match.                           | Itself                               |

## Where to read more

Each link below is a single document. Read the one that matches your task.

- Storage, tables, cost units, pricing, and migrations: [data-model.md](./data-model.md)
- How data reaches the database, and why Kiro CLI is not captured: [capture.md](./capture.md)
- Compaction events, the resolver, and the auto-compact trigger: [compaction.md](./compaction.md)
- Cost and rate-limit history over time, and the limits of its attribution:
  [cost-trajectory.md](./cost-trajectory.md)
- What the canned reports show, and how subagent cost is counted: [reports.md](./reports.md)
- The `--html` report, section by section: [html-report.md](./html-report.md)
- How cost is estimated, validated, and cross-checked: [cost-estimation.md](./cost-estimation.md)
