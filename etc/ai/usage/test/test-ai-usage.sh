#!/bin/bash
# Runs every bin/ai-usage report against a temp usage DB built from schema.sql, so a
# report whose SQL no longer matches the schema fails here. The real usage.db is never
# read or changed.

set -euo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
USAGE_DIR="$(dirname "$TEST_DIR")"
AI_USAGE="$USAGE_DIR/../../../bin/ai-usage"
WORK="$(mktemp -d)"
# /bin/bash 3.2 exits 0 when set -u aborts a script that has an EXIT trap, so the trap
# fails any run that stopped before the summary.
SUMMARY_REACHED=false
trap 'rm -rf "$WORK"; [[ "$SUMMARY_REACHED" == true ]] || exit 1' EXIT
export USAGE_DB_DIR="$WORK/db"
# --html writes under XDG_CACHE_HOME and formats local time; pin both, and the clock.
export XDG_CACHE_HOME="$WORK/cache"
export TZ=America/Chicago
REPORT="$XDG_CACHE_HOME/ai-usage/report.html"

# shellcheck disable=SC1091
source "$USAGE_DIR/lib.sh"

FAILURES=0

# Usage: check <name> <expected-exit> <expected-substring> -- <ai-usage args...>
check() {
    local name="$1" expected_rc="$2" expected_text="$3" output rc=0
    shift 4
    output="$("$AI_USAGE" "$@" 2>&1)" || rc=$?
    if [[ "$rc" -ne "$expected_rc" ]]; then
        printf 'FAIL  %s: expected exit %s, got %s\n%s\n' "$name" "$expected_rc" "$rc" "$output"
        FAILURES=$((FAILURES + 1))
    elif [[ "$output" != *"$expected_text"* ]]; then
        printf 'FAIL  %s: output lacks [%s]\n%s\n' "$name" "$expected_text" "$output"
        FAILURES=$((FAILURES + 1))
    else
        echo "ok    $name"
    fi
}

# Epochs come from sqlite, since BSD and GNU date disagree on parsing flags.
epoch() {
    sqlite3 :memory: "SELECT CAST(strftime('%s', '$1') AS INTEGER);"
}
export USAGE_NOW_EPOCH
USAGE_NOW_EPOCH="$(epoch '2026-01-02 18:00:00')"

# Usage: check_page <name> present|absent <substring>, against the last rendered report.
check_page() {
    local name="$1" want="$2" text="$3" found=absent
    [[ "$(cat "$REPORT")" == *"$text"* ]] && found=present
    if [[ "$found" == "$want" ]]; then
        echo "ok    $name"
    else
        printf 'FAIL  %s: expected [%s] %s in %s\n' "$name" "$text" "$want" "$REPORT"
        FAILURES=$((FAILURES + 1))
    fi
}

check "missing DB exits 0" 0 "No usage data yet" -- --summary
check "html with a missing DB exits 0" 0 "No usage data yet" -- --html --no-open
check "unknown flag exits 1" 1 "Usage:" -- --bogus

usage_db_init
check "empty summary" 0 "No sessions recorded yet." -- --summary
check "empty by-model" 0 "No cost snapshots recorded yet." -- --by-model
check "empty by-effort" 0 "No cost snapshots recorded yet." -- --by-effort
check "empty rate-limits" 0 "No rate-limit data recorded yet" -- --rate-limits
check "empty subagents" 0 "No subagent tasks recorded yet" -- --subagents
rm -f "$REPORT"
check "empty html" 0 "$REPORT" -- --html --no-open
check_page "html names a machine with no quota data" present "No quota data on this machine"
check_page "html charts nothing without quota data" absent "How has 7-day usage"
check_page "html names an empty cost chart" present "No cost is recorded yet this month."
check_page "html names an empty subagent table" present \
    "No subagent launch is recorded yet this month."
check_page "html does not name a 31-day window without cost" absent "last 31 days"

# shellcheck disable=SC2153 # USAGE_DB is set by lib.sh
sqlite3 "$USAGE_DB" "
    INSERT INTO sessions (tool, session_id, model, effort, started_at, updated_at,
        total_cost_usd, input_tokens, output_tokens)
    VALUES ('claude-code', 's1', 'claude-sonnet-5-5', 'medium',
        '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z', 1.25, 100, 50);
    INSERT INTO rate_limit_snapshots (tool, five_hour_used_percentage,
        seven_day_used_percentage, occurred_at)
    VALUES ('claude-code', 42, 7, '2026-01-01T00:00:00Z');
"
check "seeded summary" 0 "1.25" -- --summary
# sessions.input_tokens/output_tokens hold the latest call only, so a sum measures nothing.
summary_output="$("$AI_USAGE" --summary 2>&1)"
if [[ "$summary_output" == *input_tokens* ]]; then
    echo "FAIL  summary sums non-cumulative session token columns"
    FAILURES=$((FAILURES + 1))
else
    echo "ok    summary has no session token sums"
fi

# Session s1 switches from Sonnet at medium effort to Opus at high, so its 1.25 splits 0.50 and
# 0.75; s2 stays on Sonnet. Each report row is model, [effort,] sessions, cost.
snapshot() {
    printf "INSERT INTO cost_snapshots (tool, session_id, total_cost_usd, occurred_at, raw_json)
        VALUES ('claude-code', '%s', %s, '2026-01-01T00:00:00Z',
        '{\"model\":{\"id\":\"%s\"},\"effort\":{\"level\":\"%s\"}}');\n" "$@"
}
sqlite3 "$USAGE_DB" "
    $(snapshot s1 0.50 claude-sonnet-5-5 medium)
    $(snapshot s1 1.25 claude-opus-5-5 high)
    $(snapshot s2 2.00 claude-sonnet-5-5 medium)
    $(snapshot s2 2.00 claude-sonnet-5-5 medium)
"
check_row() {
    local name="$1" pattern="$2" output
    shift 2
    output="$("$AI_USAGE" "$@")"
    if grep -Eq "$pattern" <<<"$output"; then
        echo "ok    $name"
    else
        printf 'FAIL  %s: no row matches [%s]\n%s\n' "$name" "$pattern" "$output"
        FAILURES=$((FAILURES + 1))
    fi
}
check_row "by-model books a session's cost to each model it used" \
    '^claude-opus-5-5 +1 +0\.75 *$' --by-model
check_row "by-model counts distinct sessions and sums their deltas" \
    '^claude-sonnet-5-5 +2 +2\.50 *$' --by-model
check_row "by-effort splits a model switch by effort" \
    '^claude-opus-5-5 +high +1 +0\.75 *$' --by-effort
check_row "by-effort sums a model's cost at one effort" \
    '^claude-sonnet-5-5 +medium +2 +2\.50 *$' --by-effort
check "by-model notes how cost is booked" 0 "main session's model" -- --by-model

# Each new snapshot is its own session, so its cost is its own delta. Rows sort by family, then
# model ID, then effort: named levels, numeric budgets by value, other text, and (unset) last.
mkdir -p "$WORK/effort-order"
cp "$USAGE_DB" "$WORK/effort-order/usage.db"
raw_snapshot() {
    printf "INSERT INTO cost_snapshots (tool, session_id, total_cost_usd, occurred_at, raw_json)
        VALUES ('claude-code', '%s', %s, '2026-01-01T00:00:00Z', '%s');\n" "$1" "$2" "$3"
}
sqlite3 "$WORK/effort-order/usage.db" "
    $(snapshot h1 0.10 claude-haiku-5-5 low)
    $(raw_snapshot h2 0.20 '{"model":{"id":"claude-haiku-5-5"}}')
    $(raw_snapshot n1 0.30 '{"effort":{"level":"high"}}')
    $(snapshot o1 0.40 claude-opus-5 16000)
    $(snapshot o2 0.50 claude-opus-5 8000)
    $(snapshot o3 0.60 claude-opus-5 max)
    $(snapshot o4 0.05 claude-opus-5 low)
    $(snapshot p1 0.70 claude-opus-5-5 xhigh)
    $(snapshot p2 0.80 claude-opus-5-5 beta)
"
expected_effort_order='claude-haiku-5-5 low
claude-haiku-5-5 (unset)
claude-sonnet-5-5 medium
claude-opus-5 low
claude-opus-5 max
claude-opus-5 8000
claude-opus-5 16000
claude-opus-5-5 high
claude-opus-5-5 xhigh
claude-opus-5-5 beta
(unknown) high'
actual_effort_order="$(USAGE_DB_DIR="$WORK/effort-order" "$AI_USAGE" --by-effort |
    awk '/^-/ {rows = 1; next} /^$/ {rows = 0} rows {print $1, $2}')"
if [[ "$actual_effort_order" == "$expected_effort_order" ]]; then
    echo "ok    by-effort orders rows by family, model ID, then effort"
else
    printf 'FAIL  by-effort orders rows by family, model ID, then effort:\n%s\n' \
        "$actual_effort_order"
    FAILURES=$((FAILURES + 1))
fi

# Haiku's cost is the highest, so by-model lists it first: ahead of Opus, which ID order would
# put before Sonnet.
mkdir -p "$WORK/by-model-cost"
cp "$USAGE_DB" "$WORK/by-model-cost/usage.db"
sqlite3 "$WORK/by-model-cost/usage.db" "$(snapshot h1 5.00 claude-haiku-5-5 low)"
expected_model_order='claude-haiku-5-5
claude-sonnet-5-5
claude-opus-5-5'
actual_model_order="$(USAGE_DB_DIR="$WORK/by-model-cost" "$AI_USAGE" --by-model |
    awk '/^-/ {rows = 1; next} /^$/ {rows = 0} rows {print $1}')"
if [[ "$actual_model_order" == "$expected_model_order" ]]; then
    echo "ok    by-model stays ordered by cost descending"
else
    printf 'FAIL  by-model stays ordered by cost descending:\n%s\n' "$actual_model_order"
    FAILURES=$((FAILURES + 1))
fi
check "seeded rate-limits" 0 "42%" -- --rate-limits

# Costs 9.00 and 10.00 sort wrongly if compared as text; the third launch is unpriced with no
# agent type, name, or model.
sqlite3 "$USAGE_DB" "
    INSERT INTO subagent_tasks (tool, parent_session_id, task_id, name, agent_type, model,
        estimated_cost_usd, started_at, updated_at)
    VALUES ('claude-code', 's1', 't1', 'Review nine', 'doubt-reviewer', 'claude-opus-5-5', 9,
        '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z'),
        ('claude-code', 's1', 't2', 'Review ten', 'doubt-reviewer', 'claude-opus-5-5', 10,
        '2026-01-02T00:00:00Z', '2026-01-02T00:00:00Z'),
        ('claude-code', 's1', 't3', NULL, NULL, NULL, NULL,
        '2026-01-03T00:00:00Z', '2026-01-03T00:00:00Z');
"
check "seeded subagents sums a type's cost" 0 "19.00" -- --subagents
check "seeded subagents shows an unknown agent type" 0 "(unknown)" -- --subagents
check "seeded subagents shows an unpriced launch" 0 "(unpriced)" -- --subagents
check "seeded subagents shows a launch name" 0 "Review ten" -- --subagents
check "seeded subagents shows an unnamed launch" 0 "(no name)" -- --subagents
check "seeded subagents keeps the cost caveat" 0 "informational only" -- --subagents
check "summary labels dollars as API-equivalent" 0 "API-equivalent" -- --summary

launch_order="$("$AI_USAGE" --subagents | grep -E 'Review (nine|ten)' | sed -E 's/.*(Review [a-z]+).*/\1/')"
if [[ "$launch_order" == $'Review ten\nReview nine' ]]; then
    echo "ok    subagent launches sort by numeric cost"
else
    printf 'FAIL  subagent launches sort by numeric cost: got [%s]\n' "$launch_order"
    FAILURES=$((FAILURES + 1))
fi

# Launches start before the boundary come from subagent_tasks, and later ones from the OTel
# tables. "Spanning launch" starts before the boundary and ends after it; it must count once.
BOUNDARY_DB_DIR="$WORK/boundary"
BOUNDARY='2026-01-02T12:00:00Z'
mkdir -p "$BOUNDARY_DB_DIR"
cp "$USAGE_DB" "$BOUNDARY_DB_DIR/usage.db"
sqlite3 "$BOUNDARY_DB_DIR/usage.db" "
    DELETE FROM subagent_tasks;
    INSERT INTO subagent_tasks (tool, parent_session_id, task_id, name, agent_type, model,
        estimated_cost_usd, started_at, updated_at)
    VALUES ('claude-code', 's1', 'w-pre', 'Writer before', 'writer-pre', 'claude-haiku-5-5', 4,
        '2026-01-01T10:00:00Z', '2026-01-01T10:00:00Z'),
        ('claude-code', 's1', 'w-span', 'Spanning launch', 'span-once', 'claude-haiku-5-5', 2,
        '2026-01-02T11:59:30Z', '2026-01-02T11:59:30Z'),
        ('claude-code', 's1', 'w-post', 'Writer after', 'writer-post', 'claude-haiku-5-5', 7,
        '2026-01-02T13:00:00Z', '2026-01-02T13:00:00Z');
    INSERT INTO otel_subagent_completed (session_id, agent_id, agent_type, model, total_tokens,
        duration_ms, event_ts)
    VALUES ('s2', 'a-post', 'otel-post', 'claude-haiku-5-5', 900, 60000, '2026-01-02T13:01:00Z'),
        ('s3', 'a-pre', 'otel-pre', 'claude-haiku-5-5', 900, 60000, '2026-01-02T11:30:00Z'),
        ('s4', 'a-span', 'otel-span', 'claude-haiku-5-5', 900, 60000, '2026-01-02T12:00:30Z');
    INSERT INTO otel_api_requests (request_id, session_id, agent_id, agent_name, model,
        cost_usd, event_ts)
    VALUES ('r1', 's2', 'a-post', 'otel-post', 'claude-haiku-5-5', 0.25, '2026-01-02T13:00:30Z'),
        ('r2', 's2', 'a-post', 'otel-post', 'claude-haiku-5-5', 0.5, '2026-01-02T13:00:40Z'),
        ('r3', 's3', 'a-pre', 'otel-pre', 'claude-haiku-5-5', 9, '2026-01-02T11:30:30Z'),
        ('r4', 's4', 'a-span', 'otel-span', 'claude-haiku-5-5', 9, '2026-01-02T12:00:40Z');
"
boundary_output="$(USAGE_DB_DIR="$BOUNDARY_DB_DIR" SUBAGENT_OTEL_BOUNDARY="$BOUNDARY" \
    "$AI_USAGE" --subagents 2>&1)"

# Usage: expect_boundary <name> present|absent <substring>, against the boundary report.
expect_boundary() {
    local name="$1" mode="$2" text="$3" found=absent
    [[ "$boundary_output" == *"$text"* ]] && found=present
    if [[ "$found" == "$mode" ]]; then
        echo "ok    $name"
    else
        printf 'FAIL  %s: [%s] is %s\n%s\n' "$name" "$text" "$found" "$boundary_output"
        FAILURES=$((FAILURES + 1))
    fi
}

expect_boundary "boundary keeps a writer launch before it" present "Writer before"
expect_boundary "boundary drops a writer launch after it" absent "Writer after"
expect_boundary "boundary keeps an OTel launch after it" present "otel-post"
expect_boundary "boundary sums an OTel launch's api_request cost" present "0.75"
expect_boundary "boundary drops an OTel launch before it" absent "otel-pre"
expect_boundary "boundary drops an OTel launch that spans it" absent "otel-span"
expect_boundary "boundary labels writer launches as estimated" present "estimated"
expect_boundary "boundary labels OTel launches as reported" present "reported"
span_count="$(grep -c 'Spanning launch' <<<"$boundary_output" || true)"
if [[ "$span_count" == 1 ]]; then
    echo "ok    boundary counts a launch that spans it once"
else
    printf 'FAIL  boundary counts a launch that spans it once: %s rows\n%s\n' "$span_count" \
        "$boundary_output"
    FAILURES=$((FAILURES + 1))
fi

check "html rejects an unknown option" 1 "unknown option --bogus" -- --html --no-open --bogus
# Each render first removes the last page, so check_page never reads a stale one.
rm -f "$REPORT"
check "html prints the report path" 0 "$REPORT" -- --html --no-open
csp="default-src 'none'; style-src 'unsafe-inline'; img-src data:; base-uri 'none';"
csp+=" form-action 'none'"
check_page "html sets the full CSP" present "Content-Security-Policy\" content=\"$csp\""
check_page "html has no script" absent "<script"
check_page "html shows generated-at in local time" present "Generated 2026-01-02 12:00:00 (UTC−6)"
check_page "html lists page caveats" present "Quota is account-wide"

# The page wraps hyphenated ids, dates, and amounts in a no-wrap span.
nw() { printf '<span class="nw">%s</span>' "$1"; }

# Model ids reach the page as series labels; a hostile one must render inert. It matches no
# family, so it lands in Other.
hostile='</script><!--&"'
cost_row() {
    printf "('claude-code', '%s', %s, '2026-01-02T00:00:00Z', %s)" "$1" "$2" "$(sql_str "$3")"
}
sqlite3 "$USAGE_DB" "INSERT INTO cost_snapshots (tool, session_id, total_cost_usd, occurred_at,
    raw_json) VALUES $(cost_row hostile 5 "$(jq -nc --arg id "$hostile" '{model: {id: $id}}')"),
    $(cost_row no-model 0.10 '{}'), $(cost_row haiku 0.05 '{"model":{"id":"claude-haiku-5-5"}}');"
# An unpriced launch inside the window with a hostile name, and a priced one before the window.
sqlite3 "$USAGE_DB" "INSERT INTO subagent_tasks (tool, parent_session_id, task_id, name,
        estimated_cost_usd, started_at, updated_at)
    VALUES ('claude-code', 's1', 't4', $(sql_str "$hostile"), NULL, '2026-01-02T01:00:00Z',
        '2026-01-02T01:00:00Z'),
        ('claude-code', 's1', 't5', 'Old review', 50, '2025-11-01T00:00:00Z',
        '2025-11-01T00:00:00Z');"
rm -f "$REPORT"
check "html renders a seeded DB" 0 "$REPORT" -- --html --no-open
check_page "html escapes a hostile model id" present "&lt;/script&gt;&lt;!--&amp;&quot;"
check_page "html never emits a hostile model id raw" absent "$hostile"
check_page "html shows a missing model as (unknown)" present "(unknown)"
check_page "html never renders null" absent "null"
check_page "html folds models past the fourth into Other" present "<th scope=\"col\">Other</th>"
# s1 and s2 cost 3.25 on 2025-12-31 local time; the other three 5.15 on 2026-01-01.
check_page "html books a day's cost per model" present \
    "2025-12-31</span></th><td></td><td>\$2.50</td><td>\$0.75</td><td></td><td>\$3.25</td>"
check_page "html fills a day with no cost" present \
    "2026-01-02</span></th><td></td><td></td><td></td><td></td><td>\$0.00</td>"
check_page "html scales the cost axis to a 1-2-5 step" present ">\$8</text>"
check_page "html leaves a 2px gap under each upper segment" present \
    '<rect class="s3" x="100.2" y="140.6" width="206.3" height="18.6">'
check_page "html stacks the grey Other on top" present \
    '<rect class="s4" x="394.9" y="88.3" width="206.3" height="138.3">'
check_page "html labels API-rate dollars" present "Dollars are at API rates."
check_page "html never calls cost spend" absent "spend"
# The seeded DB has quota rows, so the page shows the quota tiles and no cost pace.
check_page "html keeps the quota heading when quota rows exist" present \
    "Am I on pace to run out of quota?"
check_page "html shows no cost pace beside quota tiles" absent "How fast is cost building up?"
check_page "html keeps the 31-day wording beside quota tiles" present "for up to 31 days."
check_page "html does not word the daily chart for the month beside quota tiles" absent \
    "yet this month"
check_page "html shows no month cost chart beside the quota burn-up" absent \
    "How has cost built up this month?"
check_page "html lists the costliest session first" present \
    "Cost at API rates</th></tr></thead><tbody><tr><th scope=\"row\"><code title=\"hostile\">"
check_page "html gives a session its costliest model and last activity" present \
    "<code title=\"s1\">s1</code></th><td>$(nw "2025-12-31") $(nw "18:00")</td>"
check_page "html keeps a model id on one line" present \
    "<td class=\"text\">$(nw "claude-opus-5-5")</td>"
check_page "html shows a session's missing project as (unknown)" present \
    "<td class=\"text\">(unknown)</td><td>$(nw "\$1.25")</td>"
# 9.00 and 10.00 sum to 19.00 per type, not as text; the unpriced launch has no agent type.
check_page "html sums a type's priced launches, costliest first" present \
    "<tr><th scope=\"row\">$(nw "doubt-reviewer")</th><td>2</td><td>0</td><td>$(nw "\$19.00")</td>\
<td class=\"text\">Opus 100%</td><td class=\"bar-cell\" aria-hidden=\"true\">\
<span class=\"bar\" style=\"width: 100%\" title=\"Opus 100%\"><span class=\"seg s3\" \
style=\"flex: 1 1 0\" title=\"Opus: \$19.00\"></span></span></td></tr>"
check_page "html lists an unpriced type last, with no bar" present \
    "<tr><th scope=\"row\">$(nw "(unknown)")</th><td>1</td><td>1</td><td>$(nw "(unpriced)")</td>\
<td class=\"text\"></td><td class=\"bar-cell\" aria-hidden=\"true\"></td></tr></tbody>"
check_page "html never lists launch names" absent "Review ten"
check_page "html leaves out launches outside the window" absent "Old review"
check_page "html leaves out launches after the clock" absent "(no name)"
check_page "html marks launches as partial" present "Partial: subagents that finish quickly"
check_page "html notes API-rate launch estimates" present "Estimates are at API rates."
check_page "html dates transcript launch estimates" present \
    "Launches before 2026-12-18 are estimated from transcripts."
check_page "html heads API-rate launch estimates" present "Estimate at API rates</th>"
check_page "html titles the cost chart by main-session model" present \
    "What did each day cost, by main-session model?"
check_page "html says a window reopened at the same figure shows Reset" present \
    "a tile can show Reset for a window that has already reopened"
# The seeded rate-limit row has percentages but no reset times.
check_page "html shows a 7d figure with an unknown reset" present \
    "7% used</p><p>Reset time unknown."
check_page "html shows a 5h figure with an unknown reset" present \
    "42% used</p><p>Reset time unknown."

# Usage: rate_row <5h pct> <7d pct> <5h resets_at> <7d resets_at> [<seconds before now>];
# NULL for a missing value. A row is observed at the clock unless an age is given.
rate_row() {
    sqlite3 "$USAGE_DB" "INSERT INTO rate_limit_snapshots (tool, five_hour_used_percentage,
        seven_day_used_percentage, five_hour_resets_at, seven_day_resets_at, occurred_at)
        VALUES ('claude-code', $1, $2, $3, $4,
        strftime('%Y-%m-%dT%H:%M:%SZ', $((USAGE_NOW_EPOCH - ${5:-0})), 'unixepoch'));"
}

# Observed a day ago at 2.5 days in: an even pace was 36%, so 50% then was +14. Pacing that
# figure against the clock instead would read 0, on pace, from data a day old.
rate_row 32 50 $((USAGE_NOW_EPOCH + 4500)) $((USAGE_NOW_EPOCH + 302400)) 86400
rm -f "$REPORT"
check "html renders a day-old figure" 0 "$REPORT" -- --html --no-open
check_page "html paces a figure when it was observed" present "14 points over an even pace"
check_page "html names the yellow level in text" present "level-yellow\">14 points over"
check_page "html dates a day-old observation" present "most recently 2026-01-01 12:00."

# A later cost snapshot that carried the same figure shows it still held at the clock.
sqlite3 "$USAGE_DB" "INSERT INTO cost_snapshots (tool, session_id, total_cost_usd, occurred_at,
    raw_json) VALUES ('claude-code', 's1', 1.25,
    strftime('%Y-%m-%dT%H:%M:%SZ', $USAGE_NOW_EPOCH, 'unixepoch'),
    '{\"rate_limits\":{\"seven_day\":{\"used_percentage\":50,
        \"resets_at\":$((USAGE_NOW_EPOCH + 302400))}}}');"
rm -f "$REPORT"
check "html renders a figure held until the clock" 0 "$REPORT" -- --html --no-open
check_page "html takes the last observation from cost snapshots" present \
    "most recently 2026-01-02 12:00."
check_page "html shows on pace in text" present "level-on\">Level with an even pace"
split="\$1.25 from subscription sessions is an API-equivalent estimate, not money spent;"
check_page "html splits subscription dollars from API-rate dollars" present \
    "$split the other \$7.15 is at API rates."
check_page "html notes launch estimates by their own sessions" present \
    "Their sessions ran on a subscription, so these are API-equivalent estimates"
check_page "html heads subscription launch estimates" present "API-equivalent estimate</th>"

# 3.5 days into the 7d window, so an even pace is 50%. 12.5 rounds to 12 as in the statusline,
# including under a decimal-comma locale. The earlier 50% row is cleared: a lower figure in the
# same window would read as a stale report.
sqlite3 "$USAGE_DB" "DELETE FROM rate_limit_snapshots;"
rate_row 30 12.5 $((USAGE_NOW_EPOCH + 4500)) $((USAGE_NOW_EPOCH + 302400))
rm -f "$REPORT"
LC_ALL=de_DE.UTF-8 check "html renders open windows" 0 "$REPORT" -- --html --no-open
check_page "html rounds a 7d half like the statusline" present "12% used"
check_page "html shows the 7d reset in local time" present "Resets 2026-01-06 00:00, 3d 12h left"
check_page "html dates relative figures" present "left as of 2026-01-02 12:00:00."
check_page "html shows 7d pace with room" present "38 points under an even pace"
check_page "html names the room-to-ramp level" present "level-green"
check_page "html shows the 5h reset" present "Resets 2026-01-02 13:15, 1h 15m left"
check_page "html dates the last observation" present "most recently 2026-01-02 12:00."
if [[ "$(grep -o 'an even pace when' "$REPORT" | wc -l | tr -d ' ')" == 1 ]]; then
    echo "ok    html gives the 5h window no pace"
else
    echo "FAIL  html gives the 5h window no pace"
    FAILURES=$((FAILURES + 1))
fi

rate_row 31 80 $((USAGE_NOW_EPOCH + 4500)) $((USAGE_NOW_EPOCH + 302400))
rm -f "$REPORT"
check "html renders a tight 7d window" 0 "$REPORT" -- --html --no-open
check_page "html shows 7d pace over" present "30 points over an even pace"
check_page "html names the red level in text" present "well over pace"

# The 5h window resets exactly at the clock, which counts as closed. The newest row of each
# closed window is lower than the one before it, so the tiles keep the higher figures.
rate_row 35 65 "$USAGE_NOW_EPOCH" $((USAGE_NOW_EPOCH - 3600)) 60
rate_row 34 60 "$USAGE_NOW_EPOCH" $((USAGE_NOW_EPOCH - 3600))
rm -f "$REPORT"
check "html renders closed windows" 0 "$REPORT" -- --html --no-open
check_page "html shows a closed 7d window" present \
    "Reset at 2026-01-02 11:00. No figure for the new window is recorded here."
check_page "html keeps the window's highest 7d figure as secondary" present \
    "highest figure recorded for that window was 65%."
check_page "html keeps the window's highest 5h figure as secondary" present \
    "highest figure recorded for that window was 35%."
check_page "html closes a window that resets at the clock" present "Reset at 2026-01-02 12:00."
check_page "html gives a closed window no pace" absent "an even pace when"
check_page "html charts no closed window" present "No open 7-day window is recorded"

# A newer payload without the 7d window doesn't hide the older 7d row.
rate_row 20 NULL $((USAGE_NOW_EPOCH + 1800)) NULL
rm -f "$REPORT"
check "html renders a 5h-only row" 0 "$REPORT" -- --html --no-open
check_page "html keeps the 7d tile from the last 7d row" present "for that window was 65%."
check_page "html reads the 5h tile from the 5h-only row" present "20% used"

# The newest row wins even without a reset time.
rate_row 21 70 NULL NULL
rm -f "$REPORT"
check "html renders a row with no reset times" 0 "$REPORT" -- --html --no-open
check_page "html reads an unknown reset from the newest row" present \
    "70% used</p><p>Reset time unknown."

# A machine whose payloads never carried the 5h window.
mkdir -p "$WORK/seven-only"
cp "$USAGE_DB" "$WORK/seven-only/usage.db"
sqlite3 "$WORK/seven-only/usage.db" "DELETE FROM rate_limit_snapshots;
    INSERT INTO rate_limit_snapshots (tool, seven_day_used_percentage, seven_day_resets_at,
    occurred_at) VALUES ('claude-code', 5, $((USAGE_NOW_EPOCH + 3600)), '2026-01-02T18:00:00Z');"
rm -f "$REPORT"
USAGE_DB_DIR="$WORK/seven-only" check "html renders 7d data alone" 0 "$REPORT" \
    -- --html --no-open
check_page "html shows a window with no data" present \
    "<p class=\"figure\">No data</p>"

# The 5-hour tile comes before the 7-day tile.
mkdir -p "$WORK/tile-order"
cp "$USAGE_DB" "$WORK/tile-order/usage.db"
rm -f "$REPORT"
USAGE_DB_DIR="$WORK/tile-order" check "html renders quota tiles for ordering" 0 "$REPORT" \
    -- --html --no-open
tile_order_page="$(cat "$REPORT")"
if [[ "$tile_order_page" == *"5-hour window</h3>"*"7-day window</h3>"* ]]; then
    echo "ok    html lists the 5-hour tile before the 7-day tile"
else
    printf 'FAIL  html lists the 5-hour tile before the 7-day tile: %s\n' "$REPORT"
    FAILURES=$((FAILURES + 1))
fi

# Burn-up over a window opened 3.5 days before the clock. Each row is [<5h pct>, <7d pct>,
# <7d resets_at>, <seconds before now>]; only rows of the open window with a 7d figure plot.
window_end=$((USAGE_NOW_EPOCH + 302400))
mkdir -p "$WORK/burnup"
cp "$USAGE_DB" "$WORK/burnup/usage.db"
burnup_rows=""
for row in "5 90 $((window_end - 604800)) $((4 * 86400))" "6 10 $window_end $((3 * 86400))" \
    "7 NULL NULL $((2 * 86400))" "8 10 $window_end 129600" "9 30 $window_end 86400"; do
    read -r five seven resets age <<<"$row"
    burnup_rows+="('claude-code', $five, $seven, $resets,
        strftime('%Y-%m-%dT%H:%M:%SZ', $((USAGE_NOW_EPOCH - age)), 'unixepoch')),"
done
sqlite3 "$WORK/burnup/usage.db" "DELETE FROM rate_limit_snapshots; DELETE FROM cost_snapshots;
    INSERT INTO rate_limit_snapshots (tool, five_hour_used_percentage,
        seven_day_used_percentage, seven_day_resets_at, occurred_at) VALUES ${burnup_rows%,};
    INSERT INTO cost_snapshots (tool, session_id, total_cost_usd, occurred_at, raw_json)
    VALUES ('claude-code', 's1', 1, strftime('%Y-%m-%dT%H:%M:%SZ', $USAGE_NOW_EPOCH, 'unixepoch'),
        '{\"rate_limits\":{\"seven_day\":{\"used_percentage\":30,\"resets_at\":$window_end}}}');"
rm -f "$REPORT"
USAGE_DB_DIR="$WORK/burnup" check "html renders a burn-up" 0 "$REPORT" -- --html --no-open
# Day 0.5 at 10%, a repeat of 10% that adds no step, day 2.5 at 30%, then held to day 3.5. The
# previous window's 90% and the row without a 7d figure stay off the line.
check_page "html steps the burn-up from the first figure to the last observation" present \
    'd="M104.3,208H361.4V164H490"'
check_page "html draws the even-pace diagonal" present 'x1="40" y1="230" x2="940" y2="10"'
check_page "html marks steps as observed changes" present "Steps mark when this machine observed"
check_page "html labels the burn-up for screen readers" present 'aria-labelledby="burnup-title'
check_page "html labels subscription dollars" present \
    "the dollars are an API-equivalent estimate, not money spent."
check_page "html heads subscription dollars" present "API-equivalent cost</th>"
check_page "html describes subscription dollars to screen readers" present \
    "not money spent. The figures are in the table below.</desc>"
check_page "html labels the burn-up's current figure" present \
    '<text class="end-label" x="496" y="168">30%</text>'

# A 100% figure six and a half days into its window, so the label sits past day 6 and above the
# line's end. Above the top of the plot it would be clipped, so it goes under the line instead.
top_window_end=$((USAGE_NOW_EPOCH + 43200))
mkdir -p "$WORK/burnup-top"
cp "$USAGE_DB" "$WORK/burnup-top/usage.db"
sqlite3 "$WORK/burnup-top/usage.db" "DELETE FROM rate_limit_snapshots; DELETE FROM cost_snapshots;
    INSERT INTO rate_limit_snapshots (tool, five_hour_used_percentage,
        seven_day_used_percentage, seven_day_resets_at, occurred_at) VALUES ('claude-code', 5, 100,
        $top_window_end, strftime('%Y-%m-%dT%H:%M:%SZ', $((USAGE_NOW_EPOCH - 3600)), 'unixepoch'));
    INSERT INTO cost_snapshots (tool, session_id, total_cost_usd, occurred_at, raw_json)
    VALUES ('claude-code', 's1', 1, strftime('%Y-%m-%dT%H:%M:%SZ', $USAGE_NOW_EPOCH, 'unixepoch'),
        '{\"rate_limits\":{\"seven_day\":{\"used_percentage\":100,
        \"resets_at\":$top_window_end}}}');"
rm -f "$REPORT"
USAGE_DB_DIR="$WORK/burnup-top" check "html renders a burn-up at the top" 0 "$REPORT" \
    -- --html --no-open
check_page "html keeps the top figure's label inside the plot" present \
    '<text class="end-label" x="875.7" y="28" text-anchor="end">100%</text>'

# Another session's stale 20% and 40% after 50% and 60% in the same windows, with no cost
# snapshot after it. The tiles, pace, and line keep the higher figures as last seen an hour
# ago, when an even 7d pace was 49%.
mkdir -p "$WORK/stale"
cp "$USAGE_DB" "$WORK/stale/usage.db"
stale_rows=""
for row in "30 40 7200" "50 60 3600" "20 40 0"; do
    read -r five seven age <<<"$row"
    stale_rows+="('claude-code', $five, $seven, $((USAGE_NOW_EPOCH + 4500)), $window_end,
        strftime('%Y-%m-%dT%H:%M:%SZ', $((USAGE_NOW_EPOCH - age)), 'unixepoch')),"
done
sqlite3 "$WORK/stale/usage.db" "DELETE FROM rate_limit_snapshots; DELETE FROM cost_snapshots;
    INSERT INTO rate_limit_snapshots (tool, five_hour_used_percentage,
        seven_day_used_percentage, five_hour_resets_at, seven_day_resets_at, occurred_at)
    VALUES ${stale_rows%,};"
rm -f "$REPORT"
USAGE_DB_DIR="$WORK/stale" check "html renders a stale lower figure" 0 "$REPORT" \
    -- --html --no-open
check_page "html keeps the highest 7d figure over a stale one" present "60% used"
check_page "html keeps the highest 5h figure over a stale one" present "50% used"
check_page "html dates the observation to the highest figure" present \
    "most recently 2026-01-02 11:00."
check_page "html paces the highest figure when it was seen" present \
    "11 points over an even pace"
check_page "html holds the burn-up line over a stale figure" present \
    'd="M479.3,142H484.6V98H484.6"'
check_page "html says each quota figure is the window's highest" present \
    "A quota figure with a reset time is the highest recorded for its window"

# Cost snapshots carrying the 60% figure half an hour ago and the stale 40% ten minutes ago:
# only the first moves the observation.
stale_payload() {
    jq -nc --argjson pct "$1" --argjson resets "$window_end" \
        '{rate_limits: {seven_day: {used_percentage: $pct, resets_at: $resets}}}'
}
sqlite3 "$WORK/stale/usage.db" "INSERT INTO cost_snapshots (tool, session_id, total_cost_usd,
        occurred_at, raw_json)
    VALUES ('claude-code', 'fresh', 1, strftime('%Y-%m-%dT%H:%M:%SZ', $((USAGE_NOW_EPOCH - 1800)),
            'unixepoch'), $(sql_str "$(stale_payload 60)")),
        ('claude-code', 'stale', 1, strftime('%Y-%m-%dT%H:%M:%SZ', $((USAGE_NOW_EPOCH - 600)),
            'unixepoch'), $(sql_str "$(stale_payload 40)"));"
rm -f "$REPORT"
USAGE_DB_DIR="$WORK/stale" check "html renders stale cost snapshots" 0 "$REPORT" \
    -- --html --no-open
check_page "html dates the observation by a payload with the highest figure" present \
    "most recently 2026-01-02 11:30."

# Fable is in no family, so it shares slot 4 while the other three keep their fixed slots.
mkdir -p "$WORK/four"
cp "$USAGE_DB" "$WORK/four/usage.db"
four_rows=""
for row in "5be12826-7786-4294-a90e-03d9d18cb72b 4 opus" "b 3 sonnet" "c 2 fable" "d 1 haiku"; do
    read -r session usd family <<<"$row"
    four_rows+="$(cost_row "$session" "$usd" "{\"model\":{\"id\":\"claude-$family\"}}"),"
done
# Session b ran on a subscription; the seeded launches' session s1 has no cost here.
sqlite3 "$WORK/four/usage.db" "DELETE FROM cost_snapshots;
    INSERT INTO cost_snapshots (tool, session_id, total_cost_usd, occurred_at, raw_json)
    VALUES ${four_rows%,};
    UPDATE cost_snapshots SET raw_json = json_set(raw_json, '\$.rate_limits', json('{}'))
        WHERE session_id = 'b';
    INSERT INTO subagent_tasks (tool, parent_session_id, task_id, name, estimated_cost_usd,
        started_at, updated_at)
    VALUES ('claude-code', 'b', 't6', 'Subscription review', 1, '2026-01-02T00:00:00Z',
        '2026-01-02T00:00:00Z');"
# Eleven more agent types at 1.00 each: the last three past the top 10 share Other.
# The folded types (09-11) take three families, so the Other mix is their sum, not one slot.
type_rows=""
for n in 01 02 03 04 05 06 07 08 09 10 11; do
    case "$n" in
    09) model="'claude-opus-5-5'" ;;
    10) model="'claude-haiku-5-5'" ;;
    11) model="'claude-sonnet-5-5'" ;;
    *) model=NULL ;;
    esac
    type_rows+="('claude-code', 'c', 'type$n', 'type$n', $model, 1, '2026-01-02T00:00:00Z',
        '2026-01-02T00:00:00Z'),"
done
sqlite3 "$WORK/four/usage.db" "INSERT INTO subagent_tasks (tool, parent_session_id, task_id,
    agent_type, model, estimated_cost_usd, started_at, updated_at) VALUES ${type_rows%,};"
rm -f "$REPORT"
USAGE_DB_DIR="$WORK/four" check "html renders four models" 0 "$REPORT" -- --html --no-open
check_page "html shortens a session id, keeping the full id as its title" present \
    "<code title=\"5be12826-7786-4294-a90e-03d9d18cb72b\">5be12826</code>"
check_page "html gives opus its fixed slot 3" present \
    "<span class=\"swatch s3\"></span>Opus (claude-opus): \$4.00"
check_page "html gives haiku its fixed slot 1" present \
    "<span class=\"swatch s1\"></span>Haiku (claude-haiku): \$1.00"
check_page "html gives sonnet its fixed slot 2" present \
    "<span class=\"swatch s2\"></span>Sonnet (claude-sonnet): \$3.00"
check_page "html folds fable into Other" present \
    "<span class=\"swatch s4\"></span>Other (claude-fable): \$2.00"
check_page "html folds agent types past the top 10 into Other" present \
    "<tr><th scope=\"row\">$(nw "Other")</th><td>3</td><td>0</td><td>$(nw "\$3.00")</td>"
check_page "html sums the folded types' families into Other's mix" present \
    "<td>$(nw "\$3.00")</td><td class=\"text\">Haiku 33% · Sonnet 33% · Opus 33%</td>"
check_page "html heads mixed dollars plainly" present "<th scope=\"col\">Cost</th>"
check_page "html notes mixed launch estimates" present \
    "Estimates from subscription sessions are API-equivalent, not money spent"

# Family slots: IDs in one family share a slot, and a slot never moves with cost rank. Opus costs
# the most here and still takes slot 3.
mkdir -p "$WORK/families"
cp "$USAGE_DB" "$WORK/families/usage.db"
family_rows="$(cost_row f1 1 '{"model":{"id":"claude-sonnet-5"}}'),
    $(cost_row f2 2 '{"model":{"id":"claude-sonnet-5-5"}}'),
    $(cost_row f3 0.10 '{"model":{"id":"claude-sonnet-opus-x"}}'),
    $(cost_row f4 5 '{"model":{"id":"claude-opus-5[1m]"}}'),
    $(cost_row f5 0.50 '{"model":{"id":"claude-haiku-4-5-20251001"}}'),
    $(cost_row f6 0.25 '{}')"
sqlite3 "$WORK/families/usage.db" "DELETE FROM cost_snapshots;
    INSERT INTO cost_snapshots (tool, session_id, total_cost_usd, occurred_at, raw_json)
    VALUES $family_rows;"
rm -f "$REPORT"
USAGE_DB_DIR="$WORK/families" check "html renders model families" 0 "$REPORT" -- --html --no-open
check_page "html groups sonnet generations into one legend entry" present \
    "<span class=\"swatch s2\"></span>Sonnet (claude-sonnet-5-5, claude-sonnet-5, claude-sonnet-opus-x): \$3.10"
check_page "html slots a dated haiku ID as haiku" present \
    "<span class=\"swatch s1\"></span>Haiku (claude-haiku-4-5-20251001): \$0.50"
check_page "html slots a bracketed opus ID as opus, costliest or not" present \
    "<span class=\"swatch s3\"></span>Opus (claude-opus-5[1m]): \$5.00"
check_page "html folds a session with no model object into Other" present \
    "<span class=\"swatch s4\"></span>Other ((unknown)): \$0.25"

# Burn-rate scenarios, each on a copy of the seeded DB with its own local clock. A machine with no
# quota rows (Enterprise) has no rate_limits in any payload, so every scenario is API-rate. Rows
# are "<local date> <cost>", one session a day at local noon, so a DST day still buckets to its date.
local_epoch() {
    sqlite3 :memory: "SELECT CAST(strftime('%s', '$1', 'utc') AS INTEGER);"
}
burn_page() {
    local name="$1" now="$2" dir="$WORK/burn" rows="" day usd
    rm -rf "$dir"
    mkdir -p "$dir"
    cp "$USAGE_DB" "$dir/usage.db"
    while read -r day usd; do
        rows+="('claude-code', 'day-$day', $usd,
            strftime('%Y-%m-%dT%H:%M:%SZ', '$day 12:00:00', 'utc'),
            '{\"model\":{\"id\":\"claude-opus-5-5\"}}'),"
    done
    sqlite3 "$dir/usage.db" "DELETE FROM cost_snapshots; DELETE FROM rate_limit_snapshots;
        INSERT INTO cost_snapshots (tool, session_id, total_cost_usd, occurred_at, raw_json)
        VALUES ${rows%,};"
    [[ -z "${BURN_EXTRA_SQL:-}" ]] || sqlite3 "$dir/usage.db" "$BURN_EXTRA_SQL"
    rm -f "$REPORT"
    USAGE_NOW_EPOCH="$(local_epoch "$now")" USAGE_DB_DIR="$dir" check "$name" 0 "$REPORT" \
        -- --html --no-open
}
burn_tile_html() {
    local meta=""
    [[ -n "${4:-}" ]] && meta="<p class=\"meta\">$4</p>"
    printf '<div class="tile"><h3>%s</h3><p class="figure">%s</p><p>%s</p>%s</div>' "$1" "$2" "$3" "$meta"
}
same_cost_days() {
    local month="$1" first="$2" last="$3" usd="$4" day
    for ((day = first; day <= last; day++)); do
        printf '%s-%02d %s\n' "$month" "$day" "$usd"
    done
}
rate_detail() { printf "Mean of this month's %s complete days, not counting today." "$1"; }
month_detail() { printf 'Local calendar month %s, through today.' "$1"; }
projection_detail() {
    printf 'By %s, if the rate holds. Today counts as at least one day at the rate.' "$1"
}

# 2026-03-18: the 17 complete days from 03-01 cost 142 with the rest at 0, so the rate is 8.35. Today's
# 4.00 is under the rate, so it counts as 8.35 and 13 days follow: 142 + 8.35 + 13 * 8.35.
mid_month() {
    printf '%s\n' "2026-03-09 50" "2026-03-10 50" "2026-03-11 7" "2026-03-13 14" "2026-03-14 7" \
        "2026-03-16 7" "2026-03-17 7" "2026-03-18 $1"
}
burn_page "html renders a burn rate mid-month" "2026-03-18 15:00:00" < <(mid_month 4)
check_page "html averages this month's complete days before today" present \
    "$(burn_tile_html 'Daily rate' "\$8.35 a day" "$(rate_detail 17)" \
        "Last 7 complete days: \$6.00 a day, 0.72× this month's rate.")"
check_page "html books the month to date mid-month" present \
    "$(burn_tile_html 'Month to date' "\$146.00" "$(month_detail 2026-03)")"
check_page "html counts today at the rate when it is under it" present \
    "$(burn_tile_html 'Projected month end' "\$258.90" "$(projection_detail 2026-03-31)")"
check_page "html puts cost pace in the quota section's slot" present \
    "<h2>How fast is cost building up?</h2>"
check_page "html drops the quota heading without quota rows" absent \
    "Am I on pace to run out of quota?"
check_page "html names a machine with no quota data beside cost" present \
    "No quota data on this machine"
check_page "html labels Enterprise-style dollars as API rates" present "Dollars are at API rates."
check_page "html never calls the projection spend" absent "spend"
burn_page "html renders a day that costs more than the rate" "2026-03-18 15:00:00" < <(mid_month 9)
check_page "html counts today at its own cost when over the rate" present \
    "$(burn_tile_html 'Projected month end' "\$259.55" "$(projection_detail 2026-03-31)")"

# 2026-03-18 charts 31 days: the 1st to the 18th solid, then dashed to the 31st. The y axis fits
# the 258.90 projection (four steps of 100), so the solid line ends at 146/400 of the plot height
# and the dashed line at 258.90/400.
burn_page "html charts the month so far with a projection" "2026-03-18 15:00:00" < <(mid_month 4)
check_page "html puts the month chart in the burn-up slot" present \
    "<h2>How has cost built up this month?</h2>"
check_page "html drops the quota burn-up without quota rows" absent \
    "How has 7-day usage built up this window?"
check_page "html draws the projection as its own dashed path" present \
    '<path class="proj" d="M569.3,149.7L940,87.6"/>'
check_page "html labels the end of the dashed line with the projection" present \
    "text-anchor=\"end\">\$258.90</text>"
check_page "html scales the month axis to the projection" present ">\$400</text>"
check_page "html figures the month day by day" present "<td>\$4.00</td><td>\$146.00</td>"
check_page "html describes the projection in the chart" present \
    "continues from there to a projected \$258.90 on 2026-03-31"

# The daily chart and table show the month, and the rate resets with it: on 2026-03-02 only 03-01 is
# a complete day, so the rate waits for three and February's 14.00 a day does not carry over.
# Launches start well inside each month so the local boundary cannot move them: one in February,
# one in March.
BURN_EXTRA_SQL="INSERT INTO subagent_tasks (tool, parent_session_id, task_id, name, agent_type,
        estimated_cost_usd, started_at, updated_at)
    VALUES ('claude-code', 'day-2026-02-23', 'feb', 'Feb launch', 'feb-agent', 5,
        '2026-02-26T12:00:00Z', '2026-02-26T12:00:00Z'),
        ('claude-code', 'day-2026-03-01', 'mar', 'Mar launch', 'mar-agent', 7,
        '2026-03-01T18:00:00Z', '2026-03-01T18:00:00Z');" \
    burn_page "html resets the rate's history at the month boundary" "2026-03-02 15:00:00" <<EOF
2026-02-23 14
2026-02-24 14
2026-02-25 14
2026-02-26 14
2026-02-27 14
2026-02-28 14
2026-03-01 14
2026-03-02 2
EOF
check_page "html does not rate from the days before the 1st" present \
    "$(burn_tile_html 'Daily rate' 'Not enough history' 'Needs 3 complete days; 1 so far.' \
        'Last 7 days: needs 7 complete days; 1 so far.')"
check_page "html does not project from the days before the 1st" present \
    "$(burn_tile_html 'Projected month end' 'Not enough history' 'A projection needs a daily rate.')"
check_page "html leaves last month out of the daily table" absent \
    "<th scope=\"row\">$(nw "2026-02-28")</th>"
check_page "html words the daily chart for the month" present \
    "from the first day with cost this month."
check_page "html does not call the month 31 days" absent "for up to 31 days."
check_page "html totals the projects for the month only" absent "\$100.00"
check_page "html leaves last month's sessions out of the top sessions" absent \
    "title=\"day-2026-02-28\""
check_page "html keeps this month's sessions in the top sessions" present \
    "title=\"day-2026-03-01\""
check_page "html leaves last month's launches out of the agent types" absent \
    "<th scope=\"row\">$(nw "feb-agent")</th>"
check_page "html keeps this month's launches in the agent types" present \
    "<th scope=\"row\">$(nw "mar-agent")</th>"
check_page "html words the lower sections for the month" present \
    "The costliest sessions this month, counting only their cost this month."

# The 1st before any cost: the chart has nothing to show, and the rate has no complete days yet.
# February's cost does not feed it.
burn_page "html renders the 1st before any cost" "2026-03-01 09:00:00" < <(same_cost_days 2026-02 20 28 3)
check_page "html says no cost is recorded yet this month" present \
    "No cost is recorded yet this month."
check_page "html shows no rate on the 1st from last month's cost" present \
    "$(burn_tile_html 'Daily rate' 'Not enough history' 'Needs 3 complete days; 0 so far.' \
        'Last 7 days: needs 7 complete days; 0 so far.')"
check_page "html shows no projection on the 1st from last month's cost" present \
    "$(burn_tile_html 'Projected month end' 'Not enough history' 'A projection needs a daily rate.')"

# 2026-12-31: the rate is December's 140 over its 30 complete days, so 4.67; November's 500 stays
# out. No day follows today, so the projection is 140 + the larger of today's 2.00 and 4.67.
burn_page "html renders the last day of a 31-day month" "2026-12-31 15:00:00" <<EOF
2026-11-30 500
2026-12-01 99
2026-12-05 10
2026-12-20 10
2026-12-24 7
2026-12-30 14
2026-12-31 2
EOF
check_page "html books the whole month on the 31st" present \
    "$(burn_tile_html 'Month to date' "\$142.00" "$(month_detail 2026-12)")"
check_page "html projects the last day of the month from the rate" present \
    "$(burn_tile_html 'Projected month end' "\$144.67" "$(projection_detail 2026-12-31)")"
check_page "html takes the recent pace from the last 7 days of the month" present \
    "Last 7 complete days: \$3.00 a day, 0.64× this month's rate."

# A first cost after the 1st: the month to date starts there, but the rate still divides by every
# complete day since the 1st, so the idle days pull it down: 30 over 15 days is 2.00.
burn_page "html renders a first cost after the 1st" "2026-11-16 15:00:00" <<EOF
2026-11-10 6
2026-11-11 6
2026-11-12 6
2026-11-13 6
2026-11-15 6
EOF
check_page "html averages every complete day of the month" present \
    "$(burn_tile_html 'Daily rate' "\$2.00 a day" "$(rate_detail 15)" \
        "Last 7 complete days: \$4.29 a day, 2.14× this month's rate.")"
check_page "html projects a day with no cost so far at the rate" present \
    "$(burn_tile_html 'Projected month end' "\$60.00" "$(projection_detail 2026-11-30)")"

echo "2026-01-02 3" | burn_page "html renders a single day of cost" "2026-01-02 15:00:00"
check_page "html shows no rate for a first day" present \
    "$(burn_tile_html 'Daily rate' 'Not enough history' 'Needs 3 complete days; 1 so far.' \
        'Last 7 days: needs 7 complete days; 1 so far.')"
check_page "html shows no recent pace before seven complete days" present \
    "Last 7 days: needs 7 complete days; 1 so far."
check_page "html still books a single day" present \
    "$(burn_tile_html 'Month to date' "\$3.00" "$(month_detail 2026-01)")"
check_page "html draws no projection before there is a rate" absent '<path class="proj"'
check_page "html says why no projection is drawn" present "No projection is drawn"
check_page "html labels the month to date when there is no projection" present \
    "text-anchor=\"end\">\$3.00</text>"

# A leap February ends on the 29th: 19 days follow the 10th.
burn_page "html renders a leap February" "2028-02-10 15:00:00" < <(same_cost_days 2028-02 1 9 2)
check_page "html projects to the 29th of a leap February" present \
    "$(burn_tile_html 'Projected month end' "\$58.00" "$(projection_detail 2028-02-29)")"

# Spring forward on 2026-03-08 makes a 23-hour day; fall back on 2026-11-01 a 25-hour one. Each
# is still one day. Spring: 21 over 11 complete days is 1.91, so 21 + 1.91 + 1.91 * 19 is 59.20.
burn_page "html renders across spring-forward" "2026-03-12 15:00:00" < <(same_cost_days 2026-03 5 11 3)
check_page "html counts a 23-hour day as one day" present \
    "$(burn_tile_html 'Projected month end' "\$59.20" "$(projection_detail 2026-03-31)")"
burn_page "html renders across fall-back" "2026-11-04 15:00:00" <<EOF
2026-10-30 4
2026-10-31 4
2026-11-01 4
2026-11-02 4
2026-11-03 4
EOF
check_page "html counts a 25-hour day as one day" present \
    "$(burn_tile_html 'Daily rate' "\$4.00 a day" "$(rate_detail 3)" \
        "Last 7 days: needs 7 complete days; 3 so far.")"
check_page "html leaves the day before the 1st out of the daily table" absent \
    "<th scope=\"row\">$(nw "2026-10-31")</th>"
check_page "html books only this month to the month to date" present \
    "$(burn_tile_html 'Month to date' "\$12.00" "$(month_detail 2026-11)")"
check_page "html projects across fall-back" present \
    "$(burn_tile_html 'Projected month end' "\$120.00" "$(projection_detail 2026-11-30)")"

# The window is 31 days, so on the 31st of a month it still reaches the 1st; the day before that
# is out. One session a day, at local noon.
mkdir -p "$WORK/window"
cp "$USAGE_DB" "$WORK/window/usage.db"
sqlite3 "$WORK/window/usage.db" "DELETE FROM cost_snapshots;
    INSERT INTO cost_snapshots (tool, session_id, total_cost_usd, occurred_at, raw_json)
    VALUES ('claude-code', 'before', 5,
        strftime('%Y-%m-%dT%H:%M:%SZ', '2026-11-30 12:00:00', 'utc'),
        '{\"model\":{\"id\":\"claude-opus-5-5\"}}'),
        ('claude-code', 'first', 7,
        strftime('%Y-%m-%dT%H:%M:%SZ', '2026-12-01 12:00:00', 'utc'),
        '{\"model\":{\"id\":\"claude-opus-5-5\"}}');"
rm -f "$REPORT"
USAGE_NOW_EPOCH="$(sqlite3 :memory: "SELECT CAST(strftime('%s', '2026-12-31 15:00:00', 'utc')
    AS INTEGER);")" USAGE_DB_DIR="$WORK/window" check "html renders the 31st of a month" 0 \
    "$REPORT" -- --html --no-open
check_page "html reaches the 1st from the 31st" present "$(nw "2026-12-01")"
check_page "html leaves out the day before the 31-day window" absent "$(nw "2026-11-30")"
check_page "html no longer calls the window 30 days" absent "last 30 days"

# A session that began before the 31-day window adds only its in-window step there; sessions
# that began inside it (every other fixture) step from 0. An explicit null rate_limits is not a
# subscription.
mkdir -p "$WORK/straddle"
cp "$USAGE_DB" "$WORK/straddle/usage.db"
sqlite3 "$WORK/straddle/usage.db" "DELETE FROM cost_snapshots;
    INSERT INTO sessions (tool, session_id, started_at, updated_at)
    VALUES ('claude-code', 'old',
        strftime('%Y-%m-%dT%H:%M:%SZ', $((USAGE_NOW_EPOCH - 40 * 86400)), 'unixepoch'),
        strftime('%Y-%m-%dT%H:%M:%SZ', $USAGE_NOW_EPOCH, 'unixepoch'));
    INSERT INTO cost_snapshots (tool, session_id, total_cost_usd, occurred_at, raw_json)
    VALUES ('claude-code', 'old', 100,
        strftime('%Y-%m-%dT%H:%M:%SZ', $((USAGE_NOW_EPOCH - 40 * 86400)), 'unixepoch'),
        '{\"model\":{\"id\":\"claude-opus-5-5\"}}'),
        ('claude-code', 'old', 101,
        strftime('%Y-%m-%dT%H:%M:%SZ', $((USAGE_NOW_EPOCH - 3600)), 'unixepoch'),
        '{\"model\":{\"id\":\"claude-opus-5-5\"},\"rate_limits\":null}');"
rm -f "$REPORT"
USAGE_DB_DIR="$WORK/straddle" check "html renders a session older than the window" 0 "$REPORT" \
    -- --html --no-open
check_page "html books only the in-window step" present "Opus (claude-opus-5-5): \$1.00</li>"
check_page "html never books earlier cost to the window" absent "\$101.00"

check_page "html reads a null rate_limits as API rates" present "Dollars are at API rates."

# The same session with no sessions row still steps from its earlier snapshot.
sqlite3 "$WORK/straddle/usage.db" "DELETE FROM sessions WHERE session_id = 'old';"
rm -f "$REPORT"
USAGE_DB_DIR="$WORK/straddle" check "html renders a session with no sessions row" 0 "$REPORT" \
    -- --html --no-open
check_page "html books only the in-window step without a sessions row" present \
    "Opus (claude-opus-5-5): \$1.00</li>"

# A payload whose model and project are numbers still renders.
sqlite3 "$WORK/straddle/usage.db" "INSERT INTO cost_snapshots (tool, session_id,
        total_cost_usd, occurred_at, raw_json)
    VALUES ('claude-code', 'numeric', 0.5,
        strftime('%Y-%m-%dT%H:%M:%SZ', $((USAGE_NOW_EPOCH - 3600)), 'unixepoch'),
        '{\"model\":{\"id\":42},\"workspace\":{\"project_dir\":7}}');"
rm -f "$REPORT"
USAGE_DB_DIR="$WORK/straddle" check "html renders numeric payload strings" 0 "$REPORT" \
    -- --html --no-open
check_page "html renders a numeric model id" present "Other (42): \$0.50</li>"

# Project paths with a fake HOME and TMPDIR. Each row is <session> <cost> <project_dir>, all on
# Opus an hour before the clock; "-" leaves project_dir out of the payload. Nine projects outside
# the temp directories rank, so the two cheapest fold into Other with the three temp paths.
mkdir -p "$WORK/projects"
cp "$USAGE_DB" "$WORK/projects/usage.db"
project_rows=""
while read -r session cost dir; do
    payload="$(jq -nc --arg dir "$dir" '{model: {id: "claude-opus-5-5"}}
        + if $dir == "-" then {} else {workspace: {project_dir: $dir}} end')"
    project_rows+="('claude-code', '$session', $cost,
        strftime('%Y-%m-%dT%H:%M:%SZ', $((USAGE_NOW_EPOCH - 3600)), 'unixepoch'),
        $(sql_str "$payload")),"
done <<EOF
a1 5 /home/tester/a
a1 10 /home/tester/a
home 1 /home/tester
near 2 /home/testerx/b
hostile 6 /srv/$hostile
none 0.7 -
p1 0.5 /srv/p1
p2 0.5 /srv/p2
p3 0.5 /srv/p3
p4 0.5 /srv/p4
p5 0.5 /srv/p5
tmp 3 /tmp/x
private 4 /private/tmp
tmpdir 5 /var/tmpx/y
realtmp 1 /private/var/tmpx/z
EOF
sqlite3 "$WORK/projects/usage.db" "DELETE FROM cost_snapshots;
    INSERT INTO cost_snapshots (tool, session_id, total_cost_usd, occurred_at, raw_json)
    VALUES ${project_rows%,};"
rm -f "$REPORT"
HOME=/home/tester TMPDIR=/var/tmpx/ USAGE_DB_DIR="$WORK/projects" \
    check "html renders cost by project" 0 "$REPORT" -- --html --no-open
check_page "html shows a project under HOME with ~" present \
    "<th scope=\"row\">~/<wbr>a</th><td>1</td><td>$(nw "\$10.00")</td>"
check_page "html shows HOME itself as ~" present \
    "<th scope=\"row\">~</th><td>1</td><td>$(nw "\$1.00")</td>"
check_page "html keeps a sibling of HOME whole" present \
    '<th scope="row">/<wbr>home/<wbr>testerx/<wbr>b</th>'
check_page "html escapes a hostile project path" present \
    "/<wbr>srv/<wbr>&lt;/<wbr>script&gt;&lt;!--&amp;&quot;"
check_page "html shows a missing project as (unknown)" present '<th scope="row">(unknown)</th>'
check_page "html folds temp paths and the tail into Other" present \
    "<th scope=\"row\">Other</th><td>6</td><td>$(nw "\$14.00")</td>"
check_page "html never lists a temp path" absent "/tmp/x"
check_page "html folds TMPDIR into Other" absent "/var/tmpx"
check_page "html lists Other last, scaled to the costliest row" present \
    "style=\"width: 100%\" title=\"Opus 100%\"><span class=\"seg s3\" style=\"flex: 1 1 0\" \
title=\"Opus: \$14.00\"></span></span></td></tr></tbody>"
check_page "html shows a temp-directory session as such" present \
    "<code title=\"tmp\">tmp</code></th><td>$(nw "2026-01-02") $(nw "11:00")</td>\
<td class=\"text\">$(nw "claude-opus-5-5")</td><td class=\"text\">(temp directory)</td>"
if [[ "$(grep -o '<th scope="row"><code title=' "$REPORT" | wc -l | tr -d ' ')" == 10 ]]; then
    echo "ok    html lists at most 10 sessions"
else
    echo "FAIL  html lists at most 10 sessions"
    FAILURES=$((FAILURES + 1))
fi

# Stacked project bars: an all-Sonnet project, a Sonnet and Opus project with a Haiku session
# under 1%, a project under $1 split evenly, so its flex shares are checked below a total of 1, and
# two projects whose minor family sits at 0.6% and 1.4% to pin the "<1%" cut on the raw share.
mkdir -p "$WORK/mix"
cp "$USAGE_DB" "$WORK/mix/usage.db"
mix_rows=""
while read -r session cost model dir; do
    payload="$(jq -nc --arg model "$model" --arg dir "$dir" \
        '{model: {id: $model}, workspace: {project_dir: $dir}}')"
    mix_rows+="('claude-code', '$session', $cost,
        strftime('%Y-%m-%dT%H:%M:%SZ', $((USAGE_NOW_EPOCH - 3600)), 'unixepoch'),
        $(sql_str "$payload")),"
done <<EOF
s1 2 claude-sonnet-5-5 /home/tester/only-sonnet
m1 3 claude-sonnet-5-5 /home/tester/mixed
m2 1 claude-opus-5-5 /home/tester/mixed
m3 0.02 claude-haiku-5-5 /home/tester/mixed
t1 0.25 claude-sonnet-5-5 /home/tester/small
t2 0.25 claude-opus-5-5 /home/tester/small
r1 99.4 claude-sonnet-5-5 /home/tester/rounding-under
r2 0.6 claude-opus-5-5 /home/tester/rounding-under
r3 98.6 claude-sonnet-5-5 /home/tester/rounding-over
r4 1.4 claude-opus-5-5 /home/tester/rounding-over
EOF
sqlite3 "$WORK/mix/usage.db" "DELETE FROM cost_snapshots;
    INSERT INTO cost_snapshots (tool, session_id, total_cost_usd, occurred_at, raw_json)
    VALUES ${mix_rows%,};"
rm -f "$REPORT"
HOME=/home/tester USAGE_DB_DIR="$WORK/mix" \
    check "html renders stacked project bars" 0 "$REPORT" -- --html --no-open
check_page "html stacks a Sonnet-only project in one segment" present \
    "title=\"Sonnet 100%\"><span class=\"seg s2\" style=\"flex: 1 1 0\" \
title=\"Sonnet: \$2.00\"></span></span></td>"
check_page "html draws Sonnet and Opus segments by their dollars" present \
    "title=\"Haiku &lt;1% · Sonnet 75% · Opus 25%\"><span class=\"seg s2\" \
style=\"flex: 0.75 1 0\" title=\"Sonnet: \$3.00\"></span><span class=\"seg s3\" \
style=\"flex: 0.25 1 0\" title=\"Opus: \$1.00\"></span></span>"
check_page "html names a family under 1% in the text cell" present \
    "<td class=\"text\">Haiku &lt;1% · Sonnet 75% · Opus 25%</td>"
check_page "html draws no segment for a family under 1%" absent 'class="seg s1"'
check_page "html reads a 0.6% share as <1%" present \
    "<td class=\"text\">Sonnet 99% · Opus &lt;1%</td>"
check_page "html draws no segment for a 0.6% share" absent "title=\"Opus: \$0.60\""
check_page "html reads a 1.4% share as 1%" present \
    "<td class=\"text\">Sonnet 99% · Opus 1%</td>"
check_page "html draws a segment for a 1.4% share" present "title=\"Opus: \$1.40\""
check_page "html splits a project under \$1 by its shares" present \
    "<span class=\"seg s2\" style=\"flex: 0.5 1 0\" title=\"Sonnet: \$0.25\"></span>\
<span class=\"seg s3\" style=\"flex: 0.5 1 0\" title=\"Opus: \$0.25\"></span>"
check_page "html lists the families in the project legend" present \
    "<ul class=\"legend\"><li><span class=\"swatch s1\"></span>Haiku</li>\
<li><span class=\"swatch s2\"></span>Sonnet</li><li><span class=\"swatch s3\"></span>Opus</li></ul>"

rm -f "$REPORT"
USAGE_NOW_EPOCH="$(epoch '2026-07-01 17:00:00')" \
    check "html renders in daylight time" 0 "$REPORT" -- --html --no-open
check_page "html labels the daylight offset" present "Generated 2026-07-01 12:00:00 (UTC−5)"
USAGE_NOW_EPOCH=soon check "html rejects a non-numeric clock" 1 "USAGE_NOW_EPOCH" \
    -- --html --no-open

# Subagent mixes. Types rank by cost with unpriced last; a row's segments follow slot order. Haiku
# has no main-session cost, so its name comes from the fixed fallback. Zero-dollar and unpriced
# types get no bar.
mkdir -p "$WORK/agentmix"
cp "$USAGE_DB" "$WORK/agentmix/usage.db"
sqlite3 "$WORK/agentmix/usage.db" "DELETE FROM subagent_tasks; DELETE FROM cost_snapshots;
    INSERT INTO cost_snapshots (tool, session_id, total_cost_usd, occurred_at, raw_json)
    VALUES $(cost_row m-sonnet 1 '{"model":{"id":"claude-sonnet-5-5"}}'),
    $(cost_row m-opus 1 '{"model":{"id":"claude-opus-5-5"}}');
    INSERT INTO subagent_tasks (tool, parent_session_id, task_id, name, agent_type, model,
        estimated_cost_usd, started_at, updated_at)
    VALUES ('claude-code', 'm1', 'a1', 'Alpha opus', 'alpha', 'claude-opus-5-5', 3,
        '2026-01-02T00:00:00Z', '2026-01-02T00:00:00Z'),
        ('claude-code', 'm1', 'a2', 'Alpha sonnet', 'alpha', 'claude-sonnet-5-5', 1,
        '2026-01-02T00:00:00Z', '2026-01-02T00:00:00Z'),
        ('claude-code', 'm1', 'a3', 'Alpha unpriced', 'alpha', 'claude-opus-5-5', NULL,
        '2026-01-02T00:00:00Z', '2026-01-02T00:00:00Z'),
        ('claude-code', 'm1', 'b1', 'Beta', 'beta', 'claude-haiku-5-5', 2,
        '2026-01-02T00:00:00Z', '2026-01-02T00:00:00Z'),
        ('claude-code', 'm1', 'u1', 'No type', NULL, NULL, 1,
        '2026-01-02T00:00:00Z', '2026-01-02T00:00:00Z'),
        ('claude-code', 'm1', 'g1', 'Free', 'gamma', 'claude-sonnet-5-5', 0,
        '2026-01-02T00:00:00Z', '2026-01-02T00:00:00Z'),
        ('claude-code', 'm1', 'd1', 'Unpriced', 'delta', 'claude-opus-5-5', NULL,
        '2026-01-02T00:00:00Z', '2026-01-02T00:00:00Z');"
rm -f "$REPORT"
USAGE_DB_DIR="$WORK/agentmix" check "html renders subagent mixes" 0 "$REPORT" -- --html --no-open
agent_section() {
    tr -d '\n' <"$REPORT" | sed -E 's/^.*Which subagent types//; s/<\/table>.*$//'
}
agent_order="$(agent_section | grep -oE '<th scope="row"><span class="nw">[^<]+</span></th>' |
    sed -E 's/.*nw">([^<]+)<.*/\1/' | paste -sd, -)"
if [[ "$agent_order" == "alpha,beta,(unknown),gamma,delta" ]]; then
    echo "ok    subagent types rank by cost, unpriced last"
else
    printf 'FAIL  subagent types rank by cost, unpriced last: got [%s]\n' "$agent_order"
    FAILURES=$((FAILURES + 1))
fi
check_page "html stacks a type's families in slot order" present \
    "<td class=\"text\">Sonnet 25% · Opus 75%</td><td class=\"bar-cell\" aria-hidden=\"true\">\
<span class=\"bar\" style=\"width: 100%\" title=\"Sonnet 25% · Opus 75%\"><span class=\"seg s2\" \
style=\"flex: 0.25 1 0\" title=\"Sonnet: \$1.00\"></span><span class=\"seg s3\" \
style=\"flex: 0.75 1 0\" title=\"Opus: \$3.00\"></span></span></td>"
check_page "html counts an unpriced launch beside a type's priced mix" present \
    "<th scope=\"row\"><span class=\"nw\">alpha</span></th><td>3</td><td>1</td>"
check_page "html names a family no main session used by its fixed name" present \
    "<td class=\"text\">Haiku 100%</td><td class=\"bar-cell\" aria-hidden=\"true\">\
<span class=\"bar\" style=\"width: 50%\" title=\"Haiku 100%\"><span class=\"seg s1\" \
style=\"flex: 1 1 0\" title=\"Haiku: \$2.00\"></span></span></td>"
check_page "html shows a launch with no model as Other" present \
    "<td class=\"text\">Other 100%</td><td class=\"bar-cell\" aria-hidden=\"true\">\
<span class=\"bar\" style=\"width: 25%\" title=\"Other 100%\"><span class=\"seg s4\" \
style=\"flex: 1 1 0\" title=\"Other: \$1.00\"></span></span></td>"
check_page "html draws no bar for a type priced at zero" present \
    "<td>$(nw "\$0.00")</td><td class=\"text\"></td><td class=\"bar-cell\" aria-hidden=\"true\"></td>"
check_page "html draws no bar for an unpriced type" present \
    "<td>$(nw "(unpriced)")</td><td class=\"text\"></td><td class=\"bar-cell\" aria-hidden=\"true\">\
</td></tr></tbody>"
check_page "html lists a subagent-only family in the legend" present \
    "<li><span class=\"swatch s1\"></span>Haiku</li>"
check_page "html never renders null in subagent mixes" absent "null"

# With no priced launch there are no families to name, so the legend is left out. The column
# header stays.
mkdir -p "$WORK/agentlone"
cp "$USAGE_DB" "$WORK/agentlone/usage.db"
sqlite3 "$WORK/agentlone/usage.db" "DELETE FROM subagent_tasks; DELETE FROM cost_snapshots;
    INSERT INTO subagent_tasks (tool, parent_session_id, task_id, name, agent_type, model,
        estimated_cost_usd, started_at, updated_at)
    VALUES ('claude-code', 'm1', 'l1', 'Lone', 'lone', NULL, NULL,
        '2026-01-02T00:00:00Z', '2026-01-02T00:00:00Z');"
rm -f "$REPORT"
USAGE_DB_DIR="$WORK/agentlone" check "html renders an unpriced-only subagent table" 0 "$REPORT" \
    -- --html --no-open
check_page "html keeps the model mix header with no priced launch" present \
    "<th scope=\"col\" class=\"text\">Model mix</th><td aria-hidden=\"true\"></td></tr></thead>"
if grep -q 'class="legend"' <<<"$(agent_section)"; then
    echo "FAIL  html omits the subagent legend with no priced launch"
    FAILURES=$((FAILURES + 1))
else
    echo "ok    html omits the subagent legend with no priced launch"
fi

# A render that fails after the temp file exists must exit 1 and remove it. Only the final
# render passes --rawfile, so the fake jq fails there and defers to the real one elsewhere.
mkdir -p "$WORK/failing-jq"
cat >"$WORK/failing-jq/jq" <<EOF
#!/bin/bash
if [[ " \$* " == *" --rawfile "* ]]; then
    echo partial
    exit 5
fi
exec "$(command -v jq)" "\$@"
EOF
chmod +x "$WORK/failing-jq/jq"
PATH="$WORK/failing-jq:$PATH" check "html names a failed render" 1 "could not render" \
    -- --html --no-open
if [[ -n "$(find "$XDG_CACHE_HOME/ai-usage" -type f ! -name report.html)" ]]; then
    echo "FAIL  html removes its temp file after a failed render"
    FAILURES=$((FAILURES + 1))
else
    echo "ok    html removes its temp file after a failed render"
fi

# The opener fails, which must not fail the report once its path is printed.
mkdir -p "$WORK/fake-bin"
for opener in open xdg-open; do
    printf '#!/bin/bash\ntouch "%s/opened"\nexit 1\n' "$WORK" >"$WORK/fake-bin/$opener"
    chmod +x "$WORK/fake-bin/$opener"
done
rc=0
output="$(PATH="$WORK/fake-bin:$PATH" "$AI_USAGE" --html 2>&1)" || rc=$?
if ((rc == 0)) && [[ "$output" == *"$REPORT"* && -f "$WORK/opened" ]]; then
    echo "ok    html survives a failing opener"
else
    printf 'FAIL  html survives a failing opener: exit %s\n%s\n' "$rc" "$output"
    FAILURES=$((FAILURES + 1))
fi

mkdir -p "$WORK/v2" "$WORK/garbage"
sqlite3 "$WORK/v2/usage.db" 'PRAGMA user_version = 2;'
USAGE_DB_DIR="$WORK/v2" check "html names an old schema version" 1 "schema version 2" \
    -- --html --no-open
printf 'not a database' >"$WORK/garbage/usage.db"
USAGE_DB_DIR="$WORK/garbage" check "html names an unreadable DB" 1 "could not read" \
    -- --html --no-open

# Holds an exclusive lock on the DB for $1 seconds. Unlike a write lock, it blocks readers too.
hold_exclusive_lock() {
    { printf 'BEGIN EXCLUSIVE;\n' && sleep "$1"; } 2>/dev/null | sqlite3 "$USAGE_DB" >/dev/null 2>&1 &
    LOCK_PID=$!
    sleep 0.5
}

hold_exclusive_lock 2
started=$SECONDS
check "a report waits out a short lock" 0 "claude-sonnet-5-5" -- --by-model
if ((SECONDS - started >= 1)); then
    echo "ok    a report actually waited for the lock"
else
    echo "FAIL  a report actually waited for the lock: returned in under a second"
    FAILURES=$((FAILURES + 1))
fi
wait "$LOCK_PID" 2>/dev/null || true

hold_exclusive_lock 2
check "html waits out a short lock" 0 "$REPORT" -- --html --no-open
wait "$LOCK_PID" 2>/dev/null || true

# Usage: check_lock_timeout <name> <expected-substring> <ai-usage args...>
check_lock_timeout() {
    local name="$1" expected_text="$2" output rc=0 started=$SECONDS waited
    shift 2
    output="$("$AI_USAGE" "$@" 2>&1)" || rc=$?
    waited=$((SECONDS - started))
    if ((rc != 0 && waited >= 4)) && [[ "$output" == *"database is locked"* &&
        "$output" == *"$expected_text"* ]]; then
        echo "ok    $name"
    else
        printf 'FAIL  %s: exit %s after %ss\n%s\n' "$name" "$rc" "$waited" "$output"
        FAILURES=$((FAILURES + 1))
    fi
}

# Long enough to outlast two 5-second busy timeouts in a row, with margin.
hold_exclusive_lock 14
check_lock_timeout "a report fails after the timeout when the lock outlasts it" "" --by-model
check_lock_timeout "html fails after the timeout with a clear message" "could not read" \
    --html --no-open
kill "$LOCK_PID" 2>/dev/null || true
wait "$LOCK_PID" 2>/dev/null || true

SUMMARY_REACHED=true
if [[ "$FAILURES" -gt 0 ]]; then
    echo "$FAILURES check(s) failed"
    exit 1
fi
echo "all checks passed"
