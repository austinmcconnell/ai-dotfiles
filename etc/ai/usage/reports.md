# Reports

The canned reports come from `bin/ai-usage`. Run `ai-usage --help` for the full list. Query the
database directly, for example with `sqlite3`, for anything else.

- `--summary`: totals by tool, with sessions and cost.
- `--by-model`: cost and sessions by main-session model.
- `--by-effort`: cost and sessions by model, then by effort level.
- `--subagents`: subagent launches by agent type, then the 20 most expensive launches by name.
  Unpriced launches sort last and are counted separately.
- `--rate-limits`: current 5-hour and 7-day rate-limit usage, from the most recent snapshot.
- `--html`: a static report page. See [html-report.md](./html-report.md).

`--by-model` and `--by-effort` read `v_cost_deltas` rather than `sessions`. The reason is that
`sessions.model` and `sessions.effort` hold only the last value a session showed. The view splits
each session's cost into the steps between its `cost_snapshots` rows. A session that switched models
therefore has its cost split between the models it used. The `sessions` column of `--by-model`
counts it once under each model.

These reports have no token columns. `sessions.input_tokens` and `sessions.output_tokens` hold only
the latest API call, so summing them measures nothing. For token totals, use the transcripts.

## Subagent launches: two sources, split at the boundary

The subagent reports read each launch from one of two sources, chosen by its start time.
`SUBAGENT_OTEL_BOUNDARY` in `lib.sh` sets the split: 2026-12-18 18:08 UTC, which is 12:08 local.

- **Before the boundary:** `subagent_tasks`, priced from the subagent's transcript. The report
  labels these costs "estimated".
- **From the boundary on:** `otel_subagent_completed`, priced by the sum of its `cost_usd` values in
  `otel_api_requests`. Claude Code reports these. The report labels them "reported". A launch starts
  at its completion time minus its duration.

A launch that starts before the boundary and finishes after it counts once, from `subagent_tasks`.
The HTML section's basis note names the boundary date.

The two sources differ by a fixed factor. Each reported cost is 1.10 times its token cost at the
rates in `pricing.json`, with cache writes at the rate for their cache duration. Anthropic's data
residency pricing applies a 1.1x multiplier to US-only inference (`inference_geo: "us"`) on Claude
4.6 and later models, and the transcripts record that setting for these calls. The transcript
estimate does not apply the multiplier.

## Aggregates sum `sessions.total_cost_usd` alone

Any aggregate should sum `sessions.total_cost_usd` alone. Never add a subagent launch cost on top of
it, from either source. Launch costs are a separate, informational breakdown.

Claude Code's `total_cost_usd` already includes subagent spend. This was verified against the
official docs on 2026-09-25:

- The [agent SDK cost-tracking page](https://code.claude.com/docs/en/agent-sdk/cost-tracking) lists
  what each result-level field counts when subagents run. `total_cost_usd`, and `modelUsage` or
  `model_usage`, is marked "Included. Counts subagent requests alongside the top-level loop." Only
  the separate `usage` field excludes subagents.
- The [costs page](https://code.claude.com/docs/en/costs) confirms that the status line's cost field
  is the same number as the `Total cost` line in the `/usage` Session block.
- The status line page documents one subagent exclusion. It applies to the `prompt_cache` object:
  "Claude Code doesn't count subagent requests in these statistics." That is a different field from
  `cost.total_cost_usd`. The two are easy to confuse, which is why this was checked directly.

Summing `total_cost_usd` together with a subagent launch cost counts subagent spend twice.

The rule above rests on the official docs. The transcript cross-check in `cost-estimation.md`
(Decisions) supports it only weakly, so treat it as documented behavior rather than a measured one.
