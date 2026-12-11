#!/bin/bash
# Ingests the OpenTelemetry collector's JSON-lines logs into usage.db. Brings the DB to
# the newest schema first, so the shadow tables exist before the first write.

set -euo pipefail

USAGE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$USAGE_DIR/lib.sh"

OTEL_DIR="${OTEL_DIR:-$HOME/.local/share/ai-usage/otel}"

usage_db_init
mkdir -p "$OTEL_DIR"
# shellcheck disable=SC2153 # USAGE_DB is set by lib.sh
python3 "$USAGE_DIR/otel_ingest.py" \
    --db "$USAGE_DB" \
    --log "$OTEL_DIR/logs.jsonl" \
    --state "$OTEL_DIR/ingest.offset"
