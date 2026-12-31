#!/usr/bin/env sh
# Fetches the newest release of Editz and installs it for this user:
#
#   curl -fsSL https://raw.githubusercontent.com/Addonay/editz/main/install.sh | sh
#
# EDITZ_VERSION=0.1.0 takes that version instead. The program goes to
# ~/.local/bin/editz, with an entry and an icon among the desktop's apps.
# Take all of it away again with: editz --uninstall
set -eu

main() {
    if [ "$(uname -s)" != Linux ] || [ "$(uname -m)" != x86_64 ]; then
        echo "There are releases for Linux on x86_64 only. Build it yourself: zig build install-app" >&2
        exit 1
    fi
    file="editz-x86_64-linux.tar.gz"
    releases="https://github.com/Addonay/editz/releases"
    if [ -n "${EDITZ_VERSION:-}" ]; then
        url="$releases/download/v${EDITZ_VERSION#v}/$file"
    else
        url="$releases/latest/download/$file"
    fi

    temp="$(mktemp -d)"
    trap 'rm -rf "$temp"' EXIT
    echo "Fetching $url"
    if command -v curl >/dev/null 2>&1; then
        curl -fL --proto '=https' --progress-bar -o "$temp/$file" "$url"
    elif command -v wget >/dev/null 2>&1; then
        wget -O "$temp/$file" "$url"
    else
        echo "This needs curl or wget" >&2
        exit 1
    fi
    tar -xzf "$temp/$file" -C "$temp" editz
    "$temp/editz" --install
}

# All of it is here before anything runs.
main
