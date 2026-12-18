#!/bin/bash
# Renders the OTel LaunchAgents into a throwaway HOME with launchctl skipped, then checks the
# plists. Nothing is loaded into launchd, and the real ~/Library/LaunchAgents is never read or
# changed.

set -euo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$TEST_DIR/../../../.." && pwd)"
WORK="$(mktemp -d)"
SUMMARY_REACHED=false
trap 'rm -rf "$WORK"; [[ "$SUMMARY_REACHED" == true ]] || exit 1' EXIT

FAILURES=0

check() {
    local name="$1" expected="$2" actual="$3"
    if [[ "$expected" == "$actual" ]]; then
        echo "ok    $name"
    else
        echo "FAIL  $name: expected [$expected], got [$actual]"
        FAILURES=$((FAILURES + 1))
    fi
}

plist_value() {
    python3 -I -c 'import plistlib, sys; print(eval(sys.argv[2], {"p": plistlib.load(open(sys.argv[1], "rb"))}))' "$1" "$2"
}

export HOME="$WORK/home"
export OTEL_LAUNCHAGENTS_DIR="$WORK/agents"
export OTEL_LAUNCHD_SKIP_LOAD=1
mkdir -p "$HOME/.local/bin"
printf '#!/bin/bash\n' >"$HOME/.local/bin/otelcol-contrib"
chmod +x "$HOME/.local/bin/otelcol-contrib"

COLLECTOR_PLIST="$OTEL_LAUNCHAGENTS_DIR/local.ai-usage.otel-collector.plist"
INGEST_PLIST="$OTEL_LAUNCHAGENTS_DIR/local.ai-usage.otel-ingest.plist"

bash "$REPO/install/otel-launchd.sh" >/dev/null 2>&1
check "first run writes the collector agent" "yes" "$([[ -f "$COLLECTOR_PLIST" ]] && echo yes || echo no)"
check "first run writes the ingest agent" "yes" "$([[ -f "$INGEST_PLIST" ]] && echo yes || echo no)"
check "collector plist lints" "OK" "$(plutil -lint "$COLLECTOR_PLIST" >/dev/null && echo OK)"
check "ingest plist lints" "OK" "$(plutil -lint "$INGEST_PLIST" >/dev/null && echo OK)"

check "collector runs the installed binary" "$HOME/.local/bin/otelcol-contrib" \
    "$(plist_value "$COLLECTOR_PLIST" "p['ProgramArguments'][0]")"
check "collector reads the repo config" "$REPO/etc/otel/collector.yaml" \
    "$(plist_value "$COLLECTOR_PLIST" "p['ProgramArguments'][2]")"
check "collector is kept alive" "True" "$(plist_value "$COLLECTOR_PLIST" "p['KeepAlive']")"
check "collector config appends to both exports" "2" \
    "$(grep -c 'append: true' "$REPO/etc/otel/collector.yaml" || true)"
check "collector plist carries the current config hash" "1" \
    "$(grep -c "config sha256: $(shasum -a 256 "$REPO/etc/otel/collector.yaml" | awk '{print $1}')" "$COLLECTOR_PLIST" || true)"
check "collector gets the test HOME in its environment" "$HOME" \
    "$(plist_value "$COLLECTOR_PLIST" "p['EnvironmentVariables']['HOME']")"
check "ingest runs the repo script" "$REPO/etc/ai/usage/otel-ingest.sh" \
    "$(plist_value "$INGEST_PLIST" "p['ProgramArguments'][1]")"
check "ingest runs every 300 seconds" "300" "$(plist_value "$INGEST_PLIST" "p['StartInterval']")"
check "ingest gets the repo root in its environment" "$REPO" \
    "$(plist_value "$INGEST_PLIST" "p['EnvironmentVariables']['AI_DOTFILES_DIR']")"
check "no unexpanded shell variables in either plist" "0" \
    "$(cat "$COLLECTOR_PLIST" "$INGEST_PLIST" | grep -c '\$' || true)"

second_run="$(bash "$REPO/install/otel-launchd.sh" 2>&1)"
check "rerun leaves both agents unchanged" "2" "$(grep -c 'already installed' <<<"$second_run" || true)"

NOBIN_HOME="$WORK/nobin-home"
NOBIN_AGENTS="$WORK/nobin-agents"
mkdir -p "$NOBIN_HOME"
nobin_run="$(HOME="$NOBIN_HOME" OTEL_LAUNCHAGENTS_DIR="$NOBIN_AGENTS" bash "$REPO/install/otel-launchd.sh" 2>&1)"
check "missing binary writes no collector agent" "no" \
    "$([[ -e "$NOBIN_AGENTS/local.ai-usage.otel-collector.plist" ]] && echo yes || echo no)"
check "missing binary says why it skipped" "yes" \
    "$([[ "$nobin_run" == *"not found"* ]] && echo yes || echo no)"

echo
if [[ "$FAILURES" -eq 0 ]]; then
    echo "all checks passed"
else
    echo "$FAILURES check(s) failed"
fi
SUMMARY_REACHED=true
[[ "$FAILURES" -eq 0 ]]
