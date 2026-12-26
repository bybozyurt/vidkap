#!/bin/bash
# Generates the synthetic clips the end-to-end tests serve. Needs ffmpeg, no network.
set -euo pipefail

out="${1:?usage: make-media.sh <output dir>}"
[ -f "$out/.done" ] && exit 0
mkdir -p "$out/hls" "$out/dash"

ff() { ffmpeg -hide_banner -loglevel error -y "$@"; }
picture() { echo "testsrc2=size=$1:rate=30:duration=$2,noise=alls=12:allf=t"; }
tone() { echo "sine=frequency=$1:sample_rate=48000:duration=$2"; }

# A plain MP4, as on a page with <video src="...mp4">.
ff -f lavfi -i "$(picture 1280x720 20)" -f lavfi -i "$(tone 440 20)" \
   -c:v h264_videotoolbox -b:v 3M -pix_fmt yuv420p -c:a aac -movflags +faststart "$out/clip-720.mp4"

# A short clip that plays before the real video, as an advert would.
ff -f lavfi -i "$(picture 640x360 5)" -f lavfi -i "$(tone 880 5)" \
   -c:v h264_videotoolbox -b:v 1M -pix_fmt yuv420p -c:a aac -movflags +faststart "$out/advert.mp4"

# HLS with three H.264 qualities, as most streaming players use.
ff -f lavfi -i "$(picture 1920x1080 20)" -f lavfi -i "$(tone 330 20)" \
   -filter_complex "[0:v]split=3[a][b][c];[a]copy[v1];[b]scale=1280:720[v2];[c]scale=640:360[v3]" \
   -map "[v1]" -map 1:a -map "[v2]" -map 1:a -map "[v3]" -map 1:a \
   -c:v h264_videotoolbox -pix_fmt yuv420p -g 60 -b:v:0 5M -b:v:1 2500k -b:v:2 800k -c:a aac \
   -f hls -hls_time 2 -hls_playlist_type vod -master_pl_name master.m3u8 \
   -var_stream_map "v:0,a:0 v:1,a:1 v:2,a:2" \
   -hls_segment_filename "$out/hls/v%v-%03d.ts" "$out/hls/v%v.m3u8"

# DASH with VP9 + Opus only: what YouTube serves above 1080p. QuickTime cannot play it as is.
ff -f lavfi -i "$(picture 2560x1440 8)" -f lavfi -i "$(tone 550 8)" \
   -filter_complex "[0:v]split=2[a][b];[a]copy[v1];[b]scale=1280:720[v2]" \
   -map "[v1]" -map "[v2]" -map 1:a \
   -c:v libvpx-vp9 -deadline realtime -cpu-used 8 -row-mt 1 -g 60 -b:v:0 6M -b:v:1 2M -c:a libopus -b:a 128k \
   -f dash -seg_duration 2 -adaptation_sets "id=0,streams=v id=1,streams=a" "$out/dash/manifest.mpd"

# Old-style WebM: VP8 + Vorbis cannot be stored in an MP4 without converting.
ff -f lavfi -i "$(picture 854x480 8)" -f lavfi -i "$(tone 660 8)" \
   -c:v libvpx -deadline realtime -cpu-used 8 -b:v 1500k -c:a vorbis -strict experimental -ac 2 "$out/clip-vp8.webm"

touch "$out/.done"
