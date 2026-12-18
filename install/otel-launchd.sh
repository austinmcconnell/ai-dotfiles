#!/bin/bash

# ---------------------------------------------------------------
# OTel LaunchAgents (macOS)
# Keeps otelcol-contrib running and runs the subagent usage ingest every five
# minutes. launchd runs ProgramArguments without a shell, so the repo root,
# binary, and HOME are resolved here and written as absolute paths. Re-run this
# installer after moving the repo or the collector binary.
#
# To remove an agent:
#   launchctl bootout gui/$(id -u)/<label>
#   rm ~/Library/LaunchAgents/<label>.plist
# ---------------------------------------------------------------

set -euo pipefail

AI_DOTFILES_DIR="${AI_DOTFILES_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"

source "$AI_DOTFILES_DIR/install/utils.sh"

OTEL_LABEL_PREFIX="local.ai-usage"
COLLECTOR_LABEL="$OTEL_LABEL_PREFIX.otel-collector"
INGEST_LABEL="$OTEL_LABEL_PREFIX.otel-ingest"
INGEST_INTERVAL_SECONDS=300

OTELCOL_BIN="${OTELCOL_BIN:-$HOME/.local/bin/otelcol-contrib}"
COLLECTOR_CONFIG="$AI_DOTFILES_DIR/etc/otel/collector.yaml"
INGEST_SCRIPT="$AI_DOTFILES_DIR/etc/ai/usage/otel-ingest.sh"
LAUNCH_AGENTS_DIR="${OTEL_LAUNCHAGENTS_DIR:-$HOME/Library/LaunchAgents}"
LOG_DIR="$HOME/Library/Logs/ai-usage"

xml_escape() {
    printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'
}

# launchd gives jobs a minimal PATH, so Homebrew's bin dir (jq and friends) is added explicitly.
job_path() {
    local brew_path
    brew_path="$(command -v brew || true)"
    if [[ -n "$brew_path" ]]; then
        printf '%s/bin:' "$(dirname "$(dirname "$brew_path")")"
    fi
    printf '/usr/bin:/bin:/usr/sbin:/sbin'
}

collector_config_sha() {
    shasum -a 256 "$COLLECTOR_CONFIG" | awk '{print $1}'
}

# The config hash sits in the plist so editing collector.yaml changes the rendered plist, which
# makes the installer reload the running collector.
render_collector_plist() {
    cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <!-- config sha256: $(collector_config_sha) -->
    <key>Label</key>
    <string>$COLLECTOR_LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$(xml_escape "$OTELCOL_BIN")</string>
        <string>--config</string>
        <string>$(xml_escape "$COLLECTOR_CONFIG")</string>
    </array>
    <key>EnvironmentVariables</key>
    <dict>
        <key>HOME</key>
        <string>$(xml_escape "$HOME")</string>
        <key>PATH</key>
        <string>$(xml_escape "$(job_path)")</string>
    </dict>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>$(xml_escape "$LOG_DIR/otel-collector.log")</string>
    <key>StandardErrorPath</key>
    <string>$(xml_escape "$LOG_DIR/otel-collector.log")</string>
</dict>
</plist>
EOF
}

render_ingest_plist() {
    cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$INGEST_LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>/bin/bash</string>
        <string>$(xml_escape "$INGEST_SCRIPT")</string>
    </array>
    <key>EnvironmentVariables</key>
    <dict>
        <key>HOME</key>
        <string>$(xml_escape "$HOME")</string>
        <key>PATH</key>
        <string>$(xml_escape "$(job_path)")</string>
        <key>AI_DOTFILES_DIR</key>
        <string>$(xml_escape "$AI_DOTFILES_DIR")</string>
    </dict>
    <key>StartInterval</key>
    <integer>$INGEST_INTERVAL_SECONDS</integer>
    <key>RunAtLoad</key>
    <true/>
    <key>StandardOutPath</key>
    <string>$(xml_escape "$LOG_DIR/otel-ingest.log")</string>
    <key>StandardErrorPath</key>
    <string>$(xml_escape "$LOG_DIR/otel-ingest.log")</string>
</dict>
</plist>
EOF
}

is_loaded() {
    launchctl print "gui/$(id -u)/$1" >/dev/null 2>&1
}

# Writes one agent only when its content changed, then reloads it and asserts launchd has it.
# Takes the label and rendered plist so both agents go through the same seam.
install_launch_agent() {
    local label="$1" rendered="$2"
    local dest="$LAUNCH_AGENTS_DIR/$label.plist"
    local staged skip_load=false
    [[ "${OTEL_LAUNCHD_SKIP_LOAD:-0}" == "1" ]] && skip_load=true
    staged="$(mktemp)"
    printf '%s\n' "$rendered" >"$staged"
    if ! plutil -lint "$staged" >/dev/null; then
        rm -f "$staged"
        log_error "Rendered plist for $label failed plutil -lint"
        return 1
    fi

    if cmp -s "$staged" "$dest" 2>/dev/null && { [[ "$skip_load" == true ]] || is_loaded "$label"; }; then
        rm -f "$staged"
        log_info "$label already installed"
        return 0
    fi
    install -m 644 "$staged" "$dest"
    rm -f "$staged"

    if [[ "$skip_load" == true ]]; then
        log_info "Wrote $dest (load skipped)"
        return 0
    fi
    launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
    if ! launchctl bootstrap "gui/$(id -u)" "$dest"; then
        log_error "launchctl could not load $label (needs a logged-in GUI session)"
        return 1
    fi
    if ! is_loaded "$label"; then
        log_error "$label did not appear in launchd after bootstrap"
        return 1
    fi
    log_info "Loaded $label"
}

install_otel_launchd() {
    print_section_header "Configuring OpenTelemetry LaunchAgents"

    if [[ "$(uname -s)" != "Darwin" ]]; then
        log_warning "OTel LaunchAgents are macOS only — skipping"
        return 0
    fi
    if [[ ! -x "$OTELCOL_BIN" ]]; then
        log_warning "otelcol-contrib not found at $OTELCOL_BIN — skipping LaunchAgents"
        return 0
    fi

    mkdir -p "$LAUNCH_AGENTS_DIR" "$LOG_DIR"
    install_launch_agent "$COLLECTOR_LABEL" "$(render_collector_plist)" ||
        log_warning "Collector LaunchAgent not installed"
    install_launch_agent "$INGEST_LABEL" "$(render_ingest_plist)" ||
        log_warning "Ingest LaunchAgent not installed"
}

install_otel_launchd
