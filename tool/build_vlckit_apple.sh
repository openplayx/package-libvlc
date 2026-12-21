#!/usr/bin/env bash
# Entry point for the Apple VLCKit build (podspecs, SDK builds, by hand).
# Only the download tool is adjusted here: VLC checks every archive against its
# SHA512SUMS, so this cannot change the built frameworks and is left out of the
# fingerprint in ensure_vlckit_apple.sh and of the native SDK recipe.
set -euo pipefail
tool="$(cd "$(dirname "$0")" && pwd)"
export PATH="$tool/host-bin:$PATH"
exec bash "$tool/ensure_vlckit_apple.sh" "$@"
