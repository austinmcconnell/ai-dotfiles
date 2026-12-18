#!/bin/bash
# Checks the OTel collector ingest: partial lines, replay, duplicate request IDs, foreign
# services, malformed lines, and a replaced log. Every DB and log lives in a temp dir, so the
# real usage.db and collector output are never read or changed.

set -euo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
USAGE_DIR="$(dirname "$TEST_DIR")"
WORK="$(mktemp -d)"
SUMMARY_REACHED=false
trap 'rm -rf "$WORK"; [[ "$SUMMARY_REACHED" == true ]] || exit 1' EXIT

FAILURES=0
export USAGE_DB_DIR="$WORK/db"
export OTEL_DIR="$WORK/otel"
LOG="$OTEL_DIR/logs.jsonl"

check() {
    local name="$1" expected="$2" actual="$3"
    if [[ "$expected" == "$actual" ]]; then
        echo "ok    $name"
    else
        echo "FAIL  $name: expected [$expected], got [$actual]"
        FAILURES=$((FAILURES + 1))
    fi
}

db() {
    sqlite3 "$USAGE_DB_DIR/usage.db" "$1"
}

attr() {
    printf '{"key":"%s","value":{"stringValue":"%s"}}' "$1" "$2"
}

num_attr() {
    printf '{"key":"%s","value":{"doubleValue":%s}}' "$1" "$2"
}

int_attr() {
    printf '{"key":"%s","value":{"intValue":"%s"}}' "$1" "$2"
}

# One collector envelope holding one record. $1 is the service name, $2 the event name,
# and $3 the attribute list.
envelope() {
    printf '{"resourceLogs":[{"resource":{"attributes":[%s]},"scopeLogs":[{"logRecords":[{"attributes":[%s]}]}]}]}\n' \
        "$(attr service.name "$1")" "$(attr event.name "$2"),$3"
}

api_line() {
    envelope claude-code api_request "$(attr request_id "$1"),$(attr session.id s1),$(attr agent_id a1),$(num_attr cost_usd "$2"),$(int_attr input_tokens 10),$(attr event.timestamp 2026-12-11T17:00:00.000Z)"
}

subagent_line() {
    envelope claude-code subagent_completed "$(attr session.id s1),$(attr agent_id a1),$(attr agent_type general-purpose),$(int_attr total_tokens 4200),$(attr event.timestamp 2026-12-11T17:00:02.000Z)"
}

ingest() {
    bash "$USAGE_DIR/otel-ingest.sh"
}

mkdir -p "$OTEL_DIR"
api_line r1 0.5 >"$LOG"
subagent_line >>"$LOG"
envelope other-service api_request "$(attr request_id r9),$(attr session.id s1),$(num_attr cost_usd 0.9)" >>"$LOG"

ingest >/dev/null
check "first pass ingests the claude-code api request" 1 "$(db 'SELECT count(*) FROM otel_api_requests;')"
check "first pass ignores another service" 0 "$(db "SELECT count(*) FROM otel_api_requests WHERE request_id = 'r9';")"
check "first pass ingests the subagent completion" 4200 "$(db 'SELECT total_tokens FROM otel_subagent_completed;')"

full_r2="$(api_line r2 0.7)"
printf '%s' "${full_r2:0:40}" >>"$LOG"
ingest >/dev/null
check "a partial trailing line is not ingested" 0 "$(db "SELECT count(*) FROM otel_api_requests WHERE request_id = 'r2';")"

printf '%s\n' "${full_r2:40}" >>"$LOG"
ingest >/dev/null
check "the completed line is ingested once" 1 "$(db "SELECT count(*) FROM otel_api_requests WHERE request_id = 'r2';")"

ingest >/dev/null
check "replaying an unchanged log adds no rows" 2 "$(db 'SELECT count(*) FROM otel_api_requests;')"

api_line r1 0.9 >>"$LOG"
ingest >/dev/null
check "a repeated request id updates the row in place" 0.9 "$(db "SELECT cost_usd FROM otel_api_requests WHERE request_id = 'r1';")"
check "a repeated request id keeps one row" 1 "$(db "SELECT count(*) FROM otel_api_requests WHERE request_id = 'r1';")"

echo "not json" >>"$LOG"
status=0
ingest >/dev/null 2>&1 || status=$?
check "a malformed line makes the run exit non-zero" 1 "$status"

{
    printf '123\n'
    envelope claude-code api_request "$(attr request_id r5),$(int_attr input_tokens abc)"
    envelope claude-code api_request "$(attr request_id r6),$(int_attr input_tokens 1)"
    api_line r4 0.2
} >>"$LOG"
status=0
summary="$(ingest 2>/dev/null)" || status=$?
check "non-object and bad-value lines make the run exit non-zero" 1 "$status"
check "a line after bad lines is still ingested" 1 "$(db "SELECT count(*) FROM otel_api_requests WHERE request_id = 'r4';")"
check "a bad-value line writes no row" 0 "$(db "SELECT count(*) FROM otel_api_requests WHERE request_id = 'r5';")"
check "a record missing a NOT NULL column writes no row" 0 \
    "$(db "SELECT count(*) FROM otel_api_requests WHERE request_id = 'r6';")"
check "the summary counts the malformed lines" \
    "otel ingest: api_request=1 subagent_completed=0 malformed_lines=3" "$summary"

: >"$LOG"
api_line r3 0.4 >>"$LOG"
ingest >/dev/null
check "a replaced log is read from the start" 1 "$(db "SELECT count(*) FROM otel_api_requests WHERE request_id = 'r3';")"

echo
if [[ "$FAILURES" -eq 0 ]]; then
    echo "all checks passed"
else
    echo "$FAILURES check(s) failed"
fi
SUMMARY_REACHED=true
[[ "$FAILURES" -eq 0 ]]
