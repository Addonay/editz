#!/usr/bin/env sh
# Fetches the newest release of Editz and installs it for this user:
#
#   curl -fsSL https://raw.githubusercontent.com/Addonay/editz/main/install.sh | sh
#
# EDITZ_VERSION=0.1.1 takes that version instead. The program goes to
# ~/.local/bin/editz, with an entry and an icon among the desktop's apps.
# Take all of it away again with: editz --uninstall
set -eu

main() {
    if [ "$(uname -s)" != Linux ] || [ "$(uname -m)" != x86_64 ]; then
        echo "There are releases for Linux on x86_64 only. Build it yourself: zig build install-app" >&2
        exit 1
    fi
    if ! command -v curl >/dev/null 2>&1; then
        echo "This needs curl" >&2
        exit 1
    fi
    releases="https://github.com/Addonay/editz/releases"
    version="${EDITZ_VERSION:-}"
    if [ -z "$version" ]; then
        # This leads to the page of the newest release, which ends in its tag.
        version="$(curl -fsSLI --proto '=https' -o /dev/null -w '%{url_effective}' "$releases/latest")"
        version="${version##*/}"
    fi
    version="${version#v}"
    file="editz-$version-x86_64-linux.tar.gz"

    temp="$(mktemp -d)"
    trap 'rm -rf "$temp"' EXIT
    echo "Fetching Editz $version"
    curl -fL --proto '=https' --progress-bar -o "$temp/$file" "$releases/download/v$version/$file"
    tar -xzf "$temp/$file" -C "$temp" editz
    "$temp/editz" --install
}

# All of it is here before anything runs.
main
