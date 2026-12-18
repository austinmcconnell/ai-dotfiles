#!/usr/bin/env python3
"""Ingest the local OpenTelemetry collector's JSON-lines logs into usage.db.

Reads the file exporter output from the last saved byte offset, consumes only
complete lines, keeps Claude Code records, and upserts the api_request and
subagent_completed events into the shadow tables from migration 0005. The
offset is saved only after the transaction commits, so a crash replays the
batch and the upserts make the replay harmless.
"""

import argparse
import json
import os
import sqlite3
import sys

SERVICE_NAME = 'claude-code'
BUSY_TIMEOUT_SECONDS = 5.0
# IntegrityError is a record that breaks the schema. OperationalError (locked or failing
# database) is absent on purpose: it must abort the batch so the offset does not advance.
MALFORMED_LINE_ERRORS = (ValueError, TypeError, AttributeError, KeyError, sqlite3.IntegrityError)

API_REQUEST_COLUMNS = (
    'request_id',
    'session_id',
    'agent_id',
    'agent_name',
    'model',
    'effort',
    'query_source',
    'input_tokens',
    'output_tokens',
    'cache_read_tokens',
    'cache_creation_tokens',
    'cost_usd',
    'event_ts',
)

SUBAGENT_COMPLETED_COLUMNS = (
    'session_id',
    'agent_id',
    'agent_type',
    'model',
    'final_model',
    'total_tokens',
    'total_tool_uses',
    'duration_ms',
    'event_ts',
)

API_REQUEST_SQL = (
    'INSERT INTO otel_api_requests ({cols}) VALUES ({marks}) '
    'ON CONFLICT(request_id) DO UPDATE SET {updates}'
)
SUBAGENT_COMPLETED_SQL = (
    'INSERT INTO otel_subagent_completed ({cols}) VALUES ({marks}) '
    'ON CONFLICT(session_id, agent_id) DO UPDATE SET {updates}'
)

# Attribute names on each event, mapped to the column they fill. The collector
# drops the identity attributes before this point, so none are read here.
API_REQUEST_ATTRIBUTES = {
    'request_id': 'request_id',
    'session.id': 'session_id',
    'agent_id': 'agent_id',
    'agent.name': 'agent_name',
    'model': 'model',
    'effort': 'effort',
    'query_source': 'query_source',
    'input_tokens': 'input_tokens',
    'output_tokens': 'output_tokens',
    'cache_read_tokens': 'cache_read_tokens',
    'cache_creation_tokens': 'cache_creation_tokens',
    'cost_usd': 'cost_usd',
    'event.timestamp': 'event_ts',
}

SUBAGENT_COMPLETED_ATTRIBUTES = {
    'session.id': 'session_id',
    'agent_id': 'agent_id',
    'agent_type': 'agent_type',
    'model': 'model',
    'final_model': 'final_model',
    'total_tokens': 'total_tokens',
    'total_tool_uses': 'total_tool_uses',
    'duration_ms': 'duration_ms',
    'event.timestamp': 'event_ts',
}

INTEGER_COLUMNS = {
    'input_tokens',
    'output_tokens',
    'cache_read_tokens',
    'cache_creation_tokens',
    'total_tokens',
    'total_tool_uses',
    'duration_ms',
}
REAL_COLUMNS = {'cost_usd'}


def decode_value(wrapped):
    """Return the Python value of one OTLP JSON AnyValue.

    OTLP JSON writes int64 as a string, so the int branch converts it.
    """
    if 'stringValue' in wrapped:
        return wrapped['stringValue']
    if 'intValue' in wrapped:
        return int(wrapped['intValue'])
    if 'doubleValue' in wrapped:
        return float(wrapped['doubleValue'])
    if 'boolValue' in wrapped:
        return bool(wrapped['boolValue'])
    return None


def attributes_of(item):
    """Map an OTLP attribute list to a plain dict."""
    return {
        entry['key']: decode_value(entry.get('value', {}))
        for entry in item.get('attributes', [])
    }


def coerce(column, value):
    """Convert a decoded value to the column's SQLite type, or None if it cannot be."""
    if value is None:
        return None
    try:
        if column in INTEGER_COLUMNS:
            return int(value)
        if column in REAL_COLUMNS:
            return float(value)
    except (TypeError, ValueError):
        return None
    return str(value)


def row_from_attributes(attributes, mapping, columns):
    """Build the parameter tuple for one event, in column order."""
    row = {}
    for attribute, column in mapping.items():
        row[column] = coerce(column, attributes.get(attribute))
    return tuple(row.get(column) for column in columns)


def upsert_sql(template, columns):
    """Fill an upsert template for the given columns, updating every non-key column."""
    marks = ', '.join('?' for _ in columns)
    updates = ', '.join(f"{column} = excluded.{column}" for column in columns)
    return template.format(cols=', '.join(columns), marks=marks, updates=updates)


def write_api_request(conn, attributes):
    """Upsert one api_request; returns False when it has no request_id to key on."""
    if attributes.get('request_id') is None:
        return False
    row = row_from_attributes(attributes, API_REQUEST_ATTRIBUTES, API_REQUEST_COLUMNS)
    conn.execute(upsert_sql(API_REQUEST_SQL, API_REQUEST_COLUMNS), row)
    return True


def write_subagent_completed(conn, attributes):
    """Upsert one subagent_completed; returns False without a (session, agent) key."""
    if attributes.get('session.id') is None or attributes.get('agent_id') is None:
        return False
    row = row_from_attributes(
        attributes, SUBAGENT_COMPLETED_ATTRIBUTES, SUBAGENT_COMPLETED_COLUMNS
    )
    conn.execute(upsert_sql(SUBAGENT_COMPLETED_SQL, SUBAGENT_COMPLETED_COLUMNS), row)
    return True


WRITERS = {
    'api_request': write_api_request,
    'subagent_completed': write_subagent_completed,
}


def ingest_record(conn, record_attributes, counts):
    """Route one log record to its writer and count what landed."""
    event_name = record_attributes.get('event.name')
    writer = WRITERS.get(event_name)
    if writer is None:
        return
    if writer(conn, record_attributes):
        counts[event_name] = counts.get(event_name, 0) + 1


def ingest_line(conn, line, counts):
    """Ingest every Claude Code record in one collector envelope; False if the line is malformed.

    Records written before a malformed value stay written. Their upserts are idempotent, so
    replaying them cannot duplicate rows.
    """
    try:
        envelope = json.loads(line)
        for resource_log in envelope.get('resourceLogs', []):
            resource = attributes_of(resource_log.get('resource', {}))
            if resource.get('service.name') != SERVICE_NAME:
                continue
            for scope_log in resource_log.get('scopeLogs', []):
                for record in scope_log.get('logRecords', []):
                    ingest_record(conn, attributes_of(record), counts)
    except MALFORMED_LINE_ERRORS:
        return False
    return True


def read_offset(state_path):
    """Return the saved byte offset, or 0 when there is none or it is unreadable."""
    try:
        with open(state_path, encoding='utf-8') as handle:
            return max(0, int(handle.read().strip()))
    except (FileNotFoundError, ValueError):
        return 0


def write_offset(state_path, offset):
    """Save the offset atomically, so a crash never leaves a partial value."""
    tmp_path = f"{state_path}.tmp"
    with open(tmp_path, 'w', encoding='utf-8') as handle:
        handle.write(str(offset))
    os.replace(tmp_path, state_path)


def read_complete_lines(log_path, offset):
    """Return (lines, new_offset) for the complete lines after offset.

    A trailing partial line stays unread until the collector finishes writing it.
    A log shorter than the saved offset was replaced, so reading starts over.
    """
    if not os.path.exists(log_path):
        return [], 0
    size = os.path.getsize(log_path)
    if size < offset:
        offset = 0
    with open(log_path, 'rb') as handle:
        handle.seek(offset)
        chunk = handle.read()
    last_newline = chunk.rfind(b'\n')
    if last_newline < 0:
        return [], offset
    complete = chunk[: last_newline + 1]
    lines = [line for line in complete.split(b'\n') if line.strip()]
    return lines, offset + len(complete)


def ingest(db_path, log_path, state_path):
    """Ingest the new complete lines; return (counts, malformed_lines)."""
    offset = read_offset(state_path)
    lines, new_offset = read_complete_lines(log_path, offset)
    counts = {}
    malformed = 0
    if not lines:
        return counts, malformed
    conn = sqlite3.connect(db_path, timeout=BUSY_TIMEOUT_SECONDS)
    try:
        with conn:
            for line in lines:
                if not ingest_line(conn, line, counts):
                    malformed += 1
    finally:
        conn.close()
    write_offset(state_path, new_offset)
    return counts, malformed


def parse_args(argv):
    """Read the --db, --log, and --state paths."""
    parser = argparse.ArgumentParser(description='Ingest collector logs into usage.db.')
    parser.add_argument('--db', required=True, help='usage.db path (migration 0005 applied)')
    parser.add_argument('--log', required=True, help='collector logs.jsonl path')
    parser.add_argument('--state', required=True, help='saved byte offset path')
    return parser.parse_args(argv)


def main(argv=None):
    """Run one ingest pass and report the counts on stdout."""
    args = parse_args(argv)
    counts, malformed = ingest(args.db, args.log, args.state)
    print(
        'otel ingest: '
        f"api_request={counts.get('api_request', 0)} "
        f"subagent_completed={counts.get('subagent_completed', 0)} "
        f"malformed_lines={malformed}"
    )
    return 1 if malformed else 0


if __name__ == '__main__':
    sys.exit(main())
