# Cost and rate-limit trajectories

How the database records cost and rate-limit figures over time, not only as the latest value.

## Cost trajectory: `cost_snapshots`

`sessions` holds only the latest snapshot of each session. Once a session ends, only its final cost
remains. `cost_snapshots` keeps the trajectory.

It is append-only, with one row per status line firing. A row is written only when `total_cost_usd`
has changed since the session's last recorded snapshot. True no-op re-renders are skipped. Every
real cost-changing step is kept, so a session's growth survives after `sessions` overwrites it.

The changed-cost check runs entirely in SQL (`INSERT ... SELECT ... WHERE (subquery) IS NOT :cost`),
not in bash. SQLite's text rendering of a REAL can differ from jq's rendering of the same number.
For example, SQLite renders `1.0` where jq renders `1.00`. A bash string comparison would miss that
match and insert a duplicate row on every firing.

The table exists for future cost analysis, such as "does cost per turn climb as a session grows?" It
does not attribute cost by tool type. The status line reports only cumulative session totals. It
never reports a breakdown by tool call. No data in this repo can derive that finer attribution.

### Per-step view: `v_cost_deltas`

The view turns cumulative rows into steps. Each row's `cost_delta_usd` is its `total_cost_usd` minus
the session's previous snapshot. Its `model` and `effort` come from that snapshot's `raw_json`
(`model.id` and `effort.level`). The deltas sum to `sessions.total_cost_usd`.

Attribution has these limits:

- **Booked by main-session model.** `total_cost_usd` includes subagent and advisor spend. A Haiku
  subagent, or an Opus advisor call launched from a Sonnet session, therefore counts as Sonnet.
- **A step that spans a model switch** goes to the later model. The cost between the last snapshot
  before the switch and the first one after it is booked to the new model.
- **Malformed `raw_json`** gives a NULL model and effort. The reports show these as `(unknown)` and
  `(unset)`.

## Rate-limit trajectory: `rate_limit_snapshots`

This table works like `cost_snapshots`, but it has deliberately **no `session_id`**. The
`rate_limits` object (`five_hour` and `seven_day`, each with `used_percentage` and `resets_at`) is
an account-wide figure. Every open session's status line reports a figure for the same account.

A session can report an older, lower figure than another session has already written. Rows within
one window can therefore go down and then back up. The `--html` report reads each window's highest
figure for this reason. See [html-report.md](./html-report.md).

Keying rows by `session_id`, as `cost_snapshots` does, would record one real change once per open
session. Instead the table keeps one global timeline. A row is appended only when
`five_hour_used_percentage` or `seven_day_used_percentage` changes since the table's last row. The
check uses the same SQL `IS NOT` dedup as `cost_snapshots`, combined with `OR` across both columns,
since either can change alone.

Rows are written only when the payload contains `rate_limits`. That happens for claude.ai Pro, Max,
and Ultra subscribers. Enterprise and API users get no rows. The status line segments for each
account type are described in [capture.md](./capture.md).

Two sessions racing a near-simultaneous change can both pass the check and insert a duplicate row.
The check and the insert are not one atomic statement across every writer. This is accepted as
harmless. It is the same best-effort dedup as `cost_snapshots`, and closing the gap would need
cross-process locking.

`ai-usage --rate-limits` is the canned report over this table.
