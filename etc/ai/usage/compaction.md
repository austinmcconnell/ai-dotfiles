# Compaction tracking

`compaction_events` records each `PreCompact` and `PostCompact` event. It is the one table filled by
hooks rather than the status line. Claude Code's compaction hook payloads carry no token data at all
(see [capture.md](./capture.md) for why hooks are otherwise avoided). The hook
`etc/ai/hooks/log-compaction-event.sh` is wired to both events in `etc/claude-code/settings.json`.
It works around the missing data in two ways.

## Columns and their source

- **`snapshot_input_tokens`** (both events) is an approximation. It is the session's last-known
  `sessions.input_tokens` at the moment the hook fires. It is not an exact figure from the
  compaction.

- **`real_pre_tokens`, `real_post_tokens`, `cumulative_dropped_tokens`, `duration_ms`**
  (`PostCompact` only) are exact figures, but the hook does not write them. Claude Code writes a
  `compact_boundary` system message into the session transcript once compaction finishes. It carries
  a `compactMetadata` object. That write happens after the `PostCompact` hook returns. So the hook
  inserts these columns as NULL, and the resolver fills them. They stay NULL on `PreCompact` rows.

  The snapshot approximation was off by up to 5.8 times in one direction on a real compaction. That
  is why the exact columns exist, rather than trusting the snapshot alone.

- **`raw_json._diag.hook_started_at`** (`PostCompact` only) holds the payload and the millisecond
  ISO timestamp of the hook firing. It is the only sub-second time recorded for the event. Compare
  it with a boundary's `timestamp` to see how long after the hook the transcript write landed.

The hook always exits 0, including when the database is locked or unwritable. Its SQLite waits are
short: 300 ms for the version check, and 400 ms each for the snapshot read and the insert. That
keeps them inside the hook's 5-second limit.

## Resolving the real columns

Claude Code writes each `compact_boundary` record after the `PostCompact` hook runs. So a row's own
boundary is never on disk when the hook fires.

`usage_resolve_compaction_boundaries <session-id>` in `lib.sh` reads the boundaries from the
session's main transcript and from its `subagents/*.jsonl` files. A subagent's compaction fires the
hook with the main session's id and transcript path. The resolver pairs each boundary with the
session's `PostCompact` rows by time. A row and a boundary pair only when each is the other's single
candidate within 5 seconds. Rows with two candidates are ambiguous, and they stay untouched. A
session is skipped whole when its transcripts cannot all be read, or when its last line is a
half-written boundary. The pairing and the write happen in one `BEGIN IMMEDIATE` transaction, after
the files are read.

The status line runs the resolver for you. After printing, `claude-statusline.sh` looks for a
`PostCompact` row from the current session, from the last 10 minutes, with `real_pre_tokens` still
NULL. If it finds one, it starts `resolve-compaction-boundaries.sh --live <session-id>` detached. It
uses `perl`'s `POSIX::setsid`, because macOS has no `setsid` binary.

`--live` fills NULL rows only. It never overwrites or clears a value. A per-session lock directory
under `$USAGE_DB_DIR/resolve-locks/` allows one start per 2 minutes. The lock is never removed. It
ages out. So a row that never pairs costs about five scans within its 10-minute window.

A session that never renders a status line stays NULL until you run the script by hand. Examples are
headless `claude -p`, the SDK, and a session closed right after compacting.

Run the resolver by hand with:

```bash
./resolve-compaction-boundaries.sh [--apply] [session-id]
```

The default is a dry run. It prints `class|row|before|after` for every row. The class is one of
`fill`, `correct`, `same`, `ambiguous`, `neighbour`, or `unmatched`. It also prints a
`summary|rows|boundaries|paired` line for each session.

`--apply` backs up the database first, and only when something would change. Besides filling empty
rows, it replaces a wrong value. It clears a row only when that row has no candidate boundary and
holds another boundary's `preTokens`. That marks the value as a neighbour's. Any other stored value
is kept and listed as `unmatched`.

Tests: `test/test-compaction-hook.sh` and `test/test-resolve-compaction.sh`.

## Auto-compact trigger point

These figures were measured on Haiku, with no `CLAUDE_AUTOCOMPACT_PCT_OVERRIDE` set. Auto-compaction
fires about 35K tokens below the configured `autoCompactWindow`. The reserve is roughly constant. It
is not a fixed fraction of the window. A 150K window compacted at about 115.5K tokens, over five
compactions. A 250K window compacted at about 215K tokens, over three compactions. The reserve is
not confirmed for other models.

- **Measuring the trigger.** The check runs on the last API response's usage. The trigger therefore
  lies between the last turn that did not compact and the turn that did. Read those per-turn `usage`
  totals from the transcript. `real_pre_tokens` is not the trigger point. It also counts tool
  results that arrived after the check. In these runs it overshot by 2 to 3K tokens.
- **With the override.** `CLAUDE_AUTOCOMPACT_PCT_OVERRIDE=60` moved the trigger to about 60% of the
  window minus about 13K tokens. Earlier observations looked like a ratio rising from 48.5% to 57.5%
  of the window, from 100K to 600K. Those fit this formula, and the rise was an artifact of the
  override.

## Checkpoint nudge

`etc/ai/hooks/suggest-context-checkpoint.sh` is a `UserPromptSubmit` hook. It reads
`sessions.input_tokens`. It nudges you when input is 15K tokens short of the trigger. The trigger is
the configured window minus the 35K reserve above. The window comes from
`CLAUDE_CODE_AUTO_COMPACT_WINDOW` if set, and otherwise from the top-level `autoCompactWindow` in
`$CLAUDE_CONFIG_DIR/settings.json` (default `~/.claude/settings.json`). If neither gives a usable
window above 50K tokens, the trigger falls back to 350K tokens.
