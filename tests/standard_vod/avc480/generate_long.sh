#!/bin/sh
set -eu

out=${1:?usage: generate_long.sh OUTPUT_DIRECTORY}
mkdir -p "$out"
oracle="$(dirname "$0")/oracle.py"

for name in veryfast fast medium slow slow-ip5; do
  preset=$name
  params=keyint=60:min-keyint=60:scenecut=0
  if [ "$name" = slow-ip5 ]; then
    preset=slow
    params=$params:bframes=0:weightp=0
  fi
  ffmpeg -nostdin -v error -f lavfi -i testsrc2=s=854x480:r=30 -frames:v 210 \
    -c:v libx264 -crf 23 -preset "$preset" -profile:v high -pix_fmt yuv420p \
    -threads:v 1 -x264-params "$params" -video_track_timescale 30 \
    -movflags empty_moov+default_base_moof+frag_every_frame -use_editlist 0 "$out/$name.mp4"
  if [ "$name" = slow-ip5 ]; then
    python3 "$oracle" "$out/$name.mp4" --frames 210 --ip > "$out/$name-oracle.txt"
  else
    python3 "$oracle" "$out/$name.mp4" --frames 210 > "$out/$name-oracle.txt"
  fi
done
