#!/usr/bin/env bash
# Internal helpers for pinned source caches, shared FFmpeg, and build locks.
opx_checkout() {
  local url="$1" revision="$2" dir="$3"
  if [ ! -d "$dir/.git" ]; then
    git init -q "$dir"
    git -C "$dir" remote add origin "$url"
  else
    git -C "$dir" remote set-url origin "$url"
  fi
  if ! git -C "$dir" cat-file -e "$revision^{commit}" 2>/dev/null; then
    git -C "$dir" fetch -q --depth 1 origin "$revision"
  fi
  if [ "$(git -C "$dir" rev-parse HEAD 2>/dev/null || true)" != "$revision" ]; then
    git -C "$dir" checkout -q --force --detach "$revision"
    git -C "$dir" clean -fdx
  fi
}
opx_fetch_sha256() {
  local filename="$1" expected="$2" upstream_url="$3" dest="$4"
  if [ ! -f "$dest" ] || [ "$(opx_sha "$dest" | cut -d ' ' -f 1)" != "$expected" ]; then
    local downloaded=0
    if [ -n "${OPX_SOURCE_MIRROR:-}" ]; then
      if curl -fsSL --retry 3 "${OPX_SOURCE_MIRROR%/}/sha256/$expected/$filename" -o "$dest.part"; then
        downloaded=1
      elif [ "${OPX_SOURCE_MIRROR_ONLY:-0}" = 1 ]; then
        rm -f "$dest.part"
        echo "Source mirror miss (OPX_SOURCE_MIRROR_ONLY=1): $filename ($expected)" >&2
        exit 1
      fi
    fi
    if [ "$downloaded" -eq 0 ]; then
      if [ "${OPX_SOURCE_MIRROR_ONLY:-0}" = 1 ]; then
        echo "OPX_SOURCE_MIRROR is required when OPX_SOURCE_MIRROR_ONLY=1" >&2
        exit 1
      fi
      curl -fsSL --retry 3 "$upstream_url" -o "$dest.part"
    fi
    [ "$(opx_sha "$dest.part" | cut -d ' ' -f 1)" = "$expected" ] || {
      rm -f "$dest.part"
      echo "$filename checksum mismatch" >&2
      exit 1
    }
    mv "$dest.part" "$dest"
  fi
}
opx_seed_vlc_contrib_tarballs() {
  local dest_dir="$1"
  [ -n "${OPX_SOURCE_MIRROR:-}" ] || return 0
  mkdir -p "$dest_dir"
  python3 - "$OPX_SOURCE_MIRROR" "$dest_dir" <<'PY'
import os, sys, urllib.parse, urllib.request, xml.etree.ElementTree as ET
from pathlib import Path

base = sys.argv[1].rstrip('/')
dest = Path(sys.argv[2])
list_url = f"{base}/?list-type=2&prefix=vlc-contrib/"
try:
    with urllib.request.urlopen(list_url, timeout=15) as resp:
        root = ET.fromstring(resp.read())
except Exception as exc:
    if os.environ.get("OPX_SOURCE_MIRROR_ONLY") == "1":
        raise SystemExit(f"Failed to list VLC contrib mirror {list_url}: {exc}")
    sys.exit(0)

keys = [el.text for el in root.iter() if el.tag.endswith('Key') and el.text and el.text.startswith('vlc-contrib/')]
for key in keys:
    name = key[len('vlc-contrib/'):]
    if not name or '/' in name:
        continue
    target = dest / name
    if target.is_file() and target.stat().st_size > 0:
        continue
    part = dest / f".{name}.part"
    url = f"{base}/vlc-contrib/{urllib.parse.quote(name)}"
    with urllib.request.urlopen(url, timeout=120) as resp:
        part.write_bytes(resp.read())
    os.replace(part, target)
PY
}
opx_sha() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }
opx_lock() {
  local lock="$1" holder
  mkdir -p "$(dirname "$lock")"
  until mkdir "$lock" 2>/dev/null; do
    holder="$(cat "$lock/pid" 2>/dev/null || true)"
    if [ -n "$holder" ] && ! kill -0 "$holder" 2>/dev/null; then rm -rf "$lock"; continue; fi
    sleep 2
  done
  echo $$ > "$lock/pid"
  OPX_LOCK_PATH="$lock"
  trap 'rm -rf "$OPX_LOCK_PATH"' EXIT
}
opx_ensure_ffmpeg() {
  local target="$1" ff="$OPX_FFMPEG_PACKAGE/third_party/ffmpeg/$1"
  if [ ! -f "$ff/BUILD_FINGERPRINT" ] ||
     [ "$(cat "$ff/BUILD_FINGERPRINT")" != "$(bash "$OPX_FFMPEG_PACKAGE/tool/build_fingerprint.sh" "$target")" ]; then
    bash "$OPX_FFMPEG_PACKAGE/tool/build_ffmpeg.sh" "$target"
  fi
  export OPX_FFMPEG_PKGCONFIG="$ff/lib/pkgconfig"
}
# OPX_NATIVE_BUILD_HELPER: sourced by the libVLC native build entry points.
