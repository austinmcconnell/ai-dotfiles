# HTML report

`bin/ai-usage --html` writes one static page to `${XDG_CACHE_HOME:-~/.cache}/ai-usage/report.html`.
It prints the path and opens the page with `open` (macOS) or `xdg-open` (Linux). `--no-open` only
prints the path. A failing opener still exits 0, since the path is already printed.

The page has no JavaScript. Its Content-Security-Policy blocks every fetch. The page therefore works
offline and loads nothing.

## How the page is built

`etc/ai/usage/report.sh` builds the page in three steps:

1. One `sqlite3 -readonly` statement returns the page's data as a single JSON object. Every figure
   comes from one read transaction. The database uses a rollback journal, so this read blocks
   writers while it runs. Any query that scans `cost_snapshots` must bound its rows by date to keep
   that short. The table has no date index. Rows are appended in time order, though. The statement
   therefore finds the newest id before each date bound, then scans by rowid from there.
   `v_cost_deltas` cannot be bounded from outside, because its window function sees every row.
1. `report.jq` renders that object into `report.html.tmpl`. Every text field from the database
   passes through `@html`. jq does no date handling. Local-time formatting happens in SQL.
1. The page is written to a temp file in the same directory, then moved into place.

## Quota section

The quota section appears when any `rate_limit_snapshots` row carries a 7-day percentage. Otherwise
the section shows cost pace instead (see Cost pace below).

- **Which row a tile uses.** The newest row with a window's percentage picks that window. The tile
  shows the highest percentage recorded for that window, in both the 7-day and 5-hour tiles. Another
  session can write an older, lower figure after a higher one. A genuine drop within a window
  therefore does not show, and the page says so.
- **Stale rows.** A stale row that still carries the previous window's reset time is not caught. It
  shows that window until another session writes.
- **Partial rows.** A payload either carries a window's percentage and reset time together, or omits
  the window. A row without that window's percentage is skipped.
- **Tile state.** SQL sets the state. The tile is open while the reset time is ahead of the clock,
  and reset once it has passed. It is unknown when the row has no reset time. In that case the tile
  shows the row's own figure. A window with no row shows no data.
- **Last observed time.** This is the later of two times. One is the newest row in the 7-day tile's
  window that carries its figure. The other is the newest `cost_snapshots` row whose payload carried
  `rate_limits`, scanned over the last eight days. Rate-limit rows are written only when a
  percentage changes, so this covers quiet stretches. A later row with a lower figure is a stale
  report and does not count. The section shows this time.
- **Pace.** The 7-day pace is taken at the last observed time, not at the clock. A figure held since
  then says nothing about usage after it. `report.sh` formats the used percentage and the pace with
  `pace_delta` and `pace_level` from `lib.sh`, so they match the status line. The pace is worded as
  points over or under an even pace. Bash rounds 12.5 to 12, where SQLite and jq would show 13. The
  5-hour window gets no pace.
- **Burn-up chart.** The 7-day chart shows the open window only: the window the 7-day tile shows as
  open, so the two always agree. The line steps from the first recorded figure, not from zero. It
  steps up at each rise in the highest 7-day percentage so far. It holds the last figure until quota
  was last observed. The tile's figure labels the end of the line. A dashed diagonal marks an even
  pace. `report.jq` draws the SVG inline and rounds coordinates to one decimal place.

## Cost pace (no quota rows)

Without quota rows, which happens on Enterprise or API use, the section is headed "How fast is cost
building up?" It shows three tiles: the month to date, a daily rate, and a projected month end.

- **Month to date.** The cost window is 31 days, so the month to date is whole.
- **Daily rate.** The rate is the mean of this calendar month's complete days before today. A day
  with no cost counts as $0, from the 1st. Each month starts with no history, so the prior month's
  spend never feeds the rate. Today is left out, since a partial day would pull the rate down. The
  rate needs at least three complete days. Until then it reads "Not enough history", and the
  projection is withheld as well.
- **Projected month end.** The projection is the month to date before today. It adds the larger of
  today's cost so far and the rate. It then adds the rate for each full day left in the local
  calendar month. The rate is rounded to cents first. The projection extends a bursty series in a
  straight line, so treat it as an estimate.
- **Recent pace.** Beneath the daily rate, a smaller line shows the mean of the last seven complete
  days and its ratio to the rate. This recent pace is a pacing signal. It is not part of the
  projection. It needs seven complete days before it shows.

The report has no credit limit to compare against. The heading therefore does not claim whether
quota will run out.

A machine with recorded quota rows shows the quota tiles and never these. Its dollars are
API-equivalent, and quota is the constraint. A machine that has moved to Enterprise keeps showing
the quota tiles.

The month is the local calendar month. The Enterprise usage segment in the status line assumes
America/Chicago, so the two can disagree around a month boundary, away from that zone. As with every
figure here, this covers only what this machine recorded.

## Monthly chart (no quota rows)

Without quota rows, the chart slot shows the cost so far this local calendar month, under "How has
cost built up this month?"

- A solid line runs from zero on the 1st through each day's running total. The days of the month run
  along the x axis.
- When the cost pace has a daily rate, a dashed line carries today's total in a straight line to the
  projected month end. The line is labelled with that figure. Until then, no projection is drawn,
  and the label shows the month to date.
- The y axis fits the larger of the two in four 1-2-5 steps.
- A "Month figures" table lists each day's cost and running total.

The projection is the one in the cost-pace tiles, so the two always agree. The straight line is a
picture of the projection, not a forecast of each day.

## Daily cost chart

The daily cost chart stacks each local day's cost by main-session model. It covers the first day
with cost through today, for at most 31 days. The current calendar month is therefore always whole.

A machine with no quota rows shows only the local calendar month, to match the cost-pace tiles. The
project, session, and agent-type tables below show the same month. Empty days are filled.

The chart follows `v_cost_deltas`. Each snapshot's step is booked to the model in that snapshot.
Subagent cost therefore lands on the main session's model. The statement repeats the view's `lag()`
over the window's rows only. It drops a negative step where the view keeps it. So a session whose
total ever fell can sum higher here than in `--by-model`. A session whose `sessions` row says it
began before the window, or that has no `sessions` row, steps its first row from its last earlier
snapshot, not from 0. Its earlier cost stays out of the window.

Models group into Haiku, Sonnet, and Opus by family, cheapest first. Each family has a fixed colour.
Every other model shares Other, which is always grey and stacks on top. A 2px surface gap separates
stacked segments. The light-mode Sonnet aqua falls below 3:1 contrast, so the daily figures also
appear in a table.

## Projects

The project table covers the same days, grouped by the `workspace.project_dir` each snapshot
reported. A path under `$HOME` shows as `~`. The eight costliest projects get their own rows. The
rest share Other. Other holds paths under `/tmp` and `$TMPDIR`, with or without a leading
`/private`. Those are throwaway runs, not projects. Each row counts its sessions, so a session that
moved between projects counts in each row.

Each project's bar is stacked by model family, in the daily chart's fixed colours. Segments are
sized by dollars, on the same scale as the bar's length. A family under 1% of its row's dollars is
not drawn, but the Model mix column still names it. That column gives each family's whole-percent
share. It reads `<1%` for a family under 1%, so the shares may not total 100. The bar's tooltip
repeats the column. Each drawn segment has its own tooltip with its dollars. A legend above the
table lists the families in that table.

## Sessions and subagents

The two tables below cover the same days as the daily chart. The 10 costliest sessions show only
their cost in those days, with the model and project that carried most of it. A temp-directory
project shows as such, not as Other. A session shows the first 8 characters of its id, with the full
id as a hover title.

Subagent cost appears by agent type, from the launches started in those days. Launches before the
boundary come from `subagent_tasks`, and later ones from the OTel tables (see
[reports.md](./reports.md#subagent-launches-two-sources-split-at-the-boundary)). A note in the
section says which source priced its figures. Each type shows its launch count, how many launches
are unpriced, and the sum of its priced estimates. The 10 costliest types are listed, and the rest
share Other. The section is marked partial, since fast-finishing subagents can be missed. No figure
in it is added to a total. Each estimate is already inside its session's cost.

Each agent type's bar is stacked by model family, the same way, from its priced launches. The Model
mix column and legend work as they do for projects. The Other row's mix sums the types it folds in.
Unpriced launches add nothing to a mix. A type with no priced cost has no bar and an empty Model mix
cell.

## Currency labels

A session counts as a subscription session when any of its snapshots in the window carries a
`rate_limits` object. An explicit `null` does not count.

The cost sections' captions call subscription dollars an API-equivalent estimate, not money spent.
They call other dollars API-rate figures. When both appear, the captions give the amount of each.
The dollar column headers match: "Cost at API rates", "API-equivalent cost", or plain "Cost" when
the two are mixed.

The subagent section's caption and header take the subscription split from the priced launches' own
parent sessions, and name no amounts. A parent with no cost in the window counts as API-rate.

## Runtime and limits

With SQLite 3.54, the statement takes about 80 ms on a 4,600-row database with 15 days of cost. It
takes the same on a 98,000-row copy with 20 months of older history. So it grows with the window,
not with the table. The status line's busy timeout is 200 ms.

SQLite before 3.35 evaluates a CTE once per reference rather than once in total. The floor version
is therefore likely slower. That has not been measured.

The report never creates or migrates the database. A missing database prints the same message as the
other reports. A database older than schema version 3 (`v_cost_deltas`) gets a message saying the
next status line render upgrades it. `USAGE_NOW_EPOCH` overrides the clock. The tests use it with a
pinned `TZ`.

The floor is SQLite 3.25 with JSON1 (window functions), and jq 1.6.
