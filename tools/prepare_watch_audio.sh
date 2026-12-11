#!/usr/bin/env bash
# 建置期將 assets/audio/*.ogg 轉為 watchOS 專用 AAC (.m4a) 至 ios/BuddhaCounterWatch/BundledAudio/
set -euo pipefail
cd "$(dirname "$0")/.."

if ! command -v ffmpeg >/dev/null 2>&1; then
  if command -v brew >/dev/null 2>&1; then
    echo "Installing ffmpeg via Homebrew..."
    brew install ffmpeg
  else
    echo "ERROR: ffmpeg is required to prepare watchOS audio files." >&2
    exit 1
  fi
fi

dart run tools/prepare_watch_audio.dart
