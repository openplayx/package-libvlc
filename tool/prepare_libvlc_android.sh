#!/usr/bin/env bash
# Fetch pinned OpenPlayX Java/JNI and Android VLC sources before Gradle enumerates Java and resources.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
source "$root/tool/vlc-sources.env"
source "$root/tool/native_common.sh"
opx_lock "$root/third_party/.lock-android-sources"
jni="$root/third_party/libvlcjni"
opx_checkout "$LIBVLCJNI_GIT_URL" "$LIBVLCJNI_REVISION" "$jni"
opx_checkout "$VLC_GIT_URL" "$ANDROID_VLC_REVISION" "$jni/vlc"
python3 "$root/tool/ensure_android_cpufeatures.py" "$jni"
