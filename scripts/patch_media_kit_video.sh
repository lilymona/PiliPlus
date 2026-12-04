#!/usr/bin/env bash
# 给 pub-cache 中的 media_kit_video 打「换源期间保持最后一帧」补丁。
#
# 作用：VideoOutput.swift 的 _updateCallback 在 mpv 的 video-out-params 为空
# （dw/dh == 0）时直接返回，不 render、不触发 textureFrameAvailable，
# 纹理保持上一帧，消除 setDataSource 重新加载时的黑帧。
#
# 使用：
#   本地：flutter pub get 之后执行一次
#         bash scripts/patch_media_kit_video.sh
#   CI：codemagic.yaml 的 macos-release / ios-unsigned 中，在
#       "Apply patch"（其内部执行 flutter pub get）之后、Build 之前执行。
#
# 幂等：已打过则输出 already applied 并成功退出；
#       文件结构变化导致找不到锚点时非零退出，让构建失败。
#
# 调试：可用 MEDIA_KIT_VIDEO_DIR 直接指定 media_kit_video 包目录。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

PKG_DIR="$(python3 - "$ROOT" <<'PY'
import glob
import json
import os
import sys
from urllib.parse import unquote

root = sys.argv[1]
file_rel = "common/darwin/Classes/plugin/VideoOutput.swift"


def valid(path):
    return bool(path) and os.path.isfile(os.path.join(path, file_rel))


def from_package_config():
    pc = os.path.join(root, ".dart_tool", "package_config.json")
    if not os.path.isfile(pc):
        return ""
    try:
        data = json.load(open(pc, encoding="utf-8"))
    except Exception:
        return ""
    for pkg in data.get("packages", []):
        if pkg.get("name") != "media_kit_video":
            continue
        uri = pkg.get("rootUri", "")
        if uri.startswith("file://"):
            path = unquote(uri[len("file://"):])
        else:
            path = os.path.normpath(os.path.join(os.path.dirname(pc), uri))
        if valid(path):
            return path
    return ""


def from_pub_cache():
    cache = os.environ.get("PUB_CACHE") or os.path.join(os.path.expanduser("~"), ".pub-cache")
    patterns = [
        os.path.join(cache, "git", "*", "media_kit_video"),
        os.path.join(cache, "hosted", "pub.dev", "media_kit_video-*"),
    ]
    found = []
    for pattern in patterns:
        found.extend(p for p in glob.glob(pattern) if valid(p))
    return sorted(found)[-1] if found else ""


override = os.environ.get("MEDIA_KIT_VIDEO_DIR", "").strip()
if override and valid(override):
    print(os.path.abspath(override))
    sys.exit(0)
path = from_package_config() or from_pub_cache()
print(path)
PY
)"

if [ -z "$PKG_DIR" ]; then
  echo "ERROR: media_kit_video not found. Run 'flutter pub get' first." >&2
  exit 1
fi

TARGET="$PKG_DIR/common/darwin/Classes/plugin/VideoOutput.swift"
echo "media_kit_video: $PKG_DIR"

python3 - "$TARGET" <<'PY'
import sys

path = sys.argv[1]
marker = "PiliPlus: hold last frame while video-out-params unavailable"
anchor = "private func _updateCallback() {"

try:
    with open(path, encoding="utf-8") as f:
        text = f.read()
except FileNotFoundError:
    print("ERROR: VideoOutput.swift not found: " + path, file=sys.stderr)
    sys.exit(1)

if marker in text:
    print("already applied: " + path)
    sys.exit(0)

if anchor not in text:
    print("ERROR: anchor '" + anchor + "' not found in " + path, file=sys.stderr)
    sys.exit(1)

block = anchor + """
    // PiliPlus: hold last frame while video-out-params unavailable
    // 换源/重新加载期间 mpv 的 video-out-params 会短暂为空（dw/dh 为 0），
    // 此时不推进帧、也不通知 Flutter 有新帧，纹理保持上一帧，避免黑帧。
    let piliPlusParams = MPVHelpers.getVideoOutParams(handle)
    if piliPlusParams.dw == 0 || piliPlusParams.dh == 0 {
      return
    }
"""
with open(path, "w", encoding="utf-8") as f:
    f.write(text.replace(anchor, block, 1))
print("patched: " + path)
PY
