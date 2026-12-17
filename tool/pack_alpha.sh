#!/usr/bin/env bash
# Preserve the WebM alpha plane when the platform decoder only outputs RGB.
set -eu
if [ "$#" -ne 2 ]; then
  echo 'Usage: tool/pack_alpha.sh input.webm output.mp4' >&2
  exit 2
fi
ffmpeg -nostdin -n -c:v libvpx-vp9 -i "$1" \
  -filter_complex '[0:v]split[color][a];[a]alphaextract,format=yuv420p[mask];[color]format=yuv420p[rgb];[rgb][mask]hstack[packed]' \
  -map '[packed]' -map '0:a?' -c:v libx264 -crf 16 -c:a aac -movflags +faststart "$2"
