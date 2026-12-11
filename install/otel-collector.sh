#!/bin/bash

# ---------------------------------------------------------------
# OpenTelemetry Collector (contrib) Configuration
# Installs the pinned official otelcol-contrib release binary to
# ~/.local/bin. Homebrew does not package the contrib distribution, so the
# binary comes from the release tarball, verified against a pinned SHA-256.
# Bump OTELCOL_VERSION and the checksums together.
# ---------------------------------------------------------------

set -euo pipefail

AI_DOTFILES_DIR="${AI_DOTFILES_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"

source "$AI_DOTFILES_DIR/install/utils.sh"

OTELCOL_VERSION="0.167.0"
OTELCOL_BIN_DIR="$HOME/.local/bin"
OTELCOL_BIN="$OTELCOL_BIN_DIR/otelcol-contrib"
OTELCOL_RELEASE_URL="https://github.com/open-telemetry/opentelemetry-collector-releases/releases/download"

otelcol_sha256_for_arch() {
    case "$1" in
    arm64) echo "0b4da1f3a069c99d4c065ddead9247c8a10a85c10879b439231ff4057db1b798" ;;
    x86_64) echo "9178fbdcd8ea5a1cad80bb5bfa9d5c979304967e5a76444bb540e439a562e788" ;;
    *) return 1 ;;
    esac
}

otelcol_already_installed() {
    [[ -x "$OTELCOL_BIN" ]] || return 1
    local version_output
    version_output="$("$OTELCOL_BIN" --version 2>/dev/null)" || return 1
    [[ "$version_output" == *"$OTELCOL_VERSION"* ]]
}

# Downloads the release tarball into $1, verifies it against $2, and installs
# the binary. Exits non-zero on a checksum mismatch so nothing unverified lands.
otelcol_download_verified() {
    local tmp_dir="$1" expected_sha="$2" arch="$3"
    local tarball="otelcol-contrib_${OTELCOL_VERSION}_darwin_${arch/x86_64/amd64}.tar.gz"

    log_info "Downloading otelcol-contrib $OTELCOL_VERSION ($arch)"
    curl -fsSL -o "$tmp_dir/$tarball" "$OTELCOL_RELEASE_URL/v$OTELCOL_VERSION/$tarball"

    local actual_sha
    actual_sha="$(shasum -a 256 "$tmp_dir/$tarball" | awk '{print $1}')"
    if [[ "$actual_sha" != "$expected_sha" ]]; then
        log_error "SHA-256 mismatch for $tarball — not installing"
        return 1
    fi

    tar -xzf "$tmp_dir/$tarball" -C "$tmp_dir" otelcol-contrib
    mkdir -p "$OTELCOL_BIN_DIR"
    install -m 755 "$tmp_dir/otelcol-contrib" "$OTELCOL_BIN"
    log_info "Installed otelcol-contrib $OTELCOL_VERSION to $OTELCOL_BIN"
}

install_otelcol() {
    print_section_header "Configuring OpenTelemetry Collector"

    if [[ "$(uname -s)" != "Darwin" ]]; then
        log_warning "otelcol-contrib installer supports macOS only — skipping"
        return 0
    fi

    local arch expected_sha
    arch="$(uname -m)"
    if ! expected_sha="$(otelcol_sha256_for_arch "$arch")"; then
        log_warning "No pinned otelcol-contrib checksum for $arch — skipping"
        return 0
    fi

    if otelcol_already_installed; then
        log_info "otelcol-contrib $OTELCOL_VERSION already installed"
        return 0
    fi

    local tmp_dir
    tmp_dir="$(mktemp -d)"
    otelcol_download_verified "$tmp_dir" "$expected_sha" "$arch"
    rm -rf "$tmp_dir"
}

validate_otelcol_config() {
    local config="$AI_DOTFILES_DIR/etc/otel/collector.yaml"
    mkdir -p "$HOME/.local/share/ai-usage/otel"
    "$OTELCOL_BIN" validate --config "$config" >/dev/null
    log_info "otelcol config valid: $config"
}

install_otelcol
if [[ -x "$OTELCOL_BIN" ]]; then
    validate_otelcol_config
fi
