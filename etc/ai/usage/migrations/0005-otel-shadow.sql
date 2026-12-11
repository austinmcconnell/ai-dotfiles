-- Adds the OpenTelemetry shadow tables that the collector ingest fills. They sit beside
-- subagent_tasks, which the report still reads, so nothing changes for readers until the
-- cutover. Both tables upsert on their key, so re-ingesting a line is harmless. A
-- subagent's cost is the sum of its api_request rows, joined on (session_id, agent_id).
CREATE TABLE IF NOT EXISTS otel_api_requests (
    request_id           TEXT PRIMARY KEY,   -- one per API call; retries can repeat an event
    session_id           TEXT NOT NULL,
    agent_id             TEXT,               -- NULL for main-session requests
    agent_name           TEXT,               -- agent.name, subagent requests only
    model                TEXT,
    effort               TEXT,
    query_source         TEXT,               -- 'sdk' for main, 'agent:builtin:<type>' for subagents
    input_tokens         INTEGER,
    output_tokens        INTEGER,
    cache_read_tokens    INTEGER,
    cache_creation_tokens INTEGER,
    cost_usd             REAL,               -- as reported by Claude Code
    event_ts             TEXT NOT NULL       -- event.timestamp, ISO8601 UTC
);

CREATE INDEX IF NOT EXISTS otel_api_requests_agent
    ON otel_api_requests (session_id, agent_id);

CREATE TABLE IF NOT EXISTS otel_subagent_completed (
    session_id           TEXT NOT NULL,
    agent_id             TEXT NOT NULL,
    agent_type           TEXT,
    model                TEXT,
    final_model          TEXT,
    total_tokens         INTEGER,
    total_tool_uses      INTEGER,
    duration_ms          INTEGER,
    event_ts             TEXT NOT NULL,      -- event.timestamp, ISO8601 UTC
    PRIMARY KEY (session_id, agent_id)
);
