#!/usr/bin/env bash
# Фикстура плана 30: HLS fMP4 AAC 160 «как у SoundCloud» (init.mp4 + сегменты .m4s по 4 с). Старые фикстуры не трогает.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=Packages/Packer/Tests/PackerTests/Fixtures/sc-hls
mkdir -p "$OUT"
TMPD="$(mktemp -d)"
trap 'rm -rf "$TMPD"' EXIT
MASTER="$TMPD/master.wav"
Q=(-hide_banner -loglevel error -y)

# Тот же «похожий на музыку» сигнал, что в make-fixtures.sh и make-fixtures-06.sh: 10 с стерео 48 кГц.
L="0.20*sin(2*PI*220*t)+0.12*sin(2*PI*277.18*t)+0.10*sin(2*PI*329.63*t)+0.08*sin(2*PI*1760*t)*exp(-6*mod(t,0.5))+0.03*(2*random(0)-1)"
R="0.20*sin(2*PI*220*t+0.3)+0.12*sin(2*PI*277.18*t)+0.10*sin(2*PI*329.63*t+0.5)+0.08*sin(2*PI*2093*t)*exp(-6*mod(t,0.5))+0.03*(2*random(1)-1)"
ffmpeg "${Q[@]}" -f lavfi -i "aevalsrc=exprs='$L|$R':s=48000:d=10" -c:a pcm_f32le "$MASTER"

# Как aac_160k у SoundCloud: AAC-LC 160 кбит/с, 44,1 кГц, HLS fMP4 (EXT-X-MAP init.mp4 + data%03d.m4s).
( cd "$TMPD" && ffmpeg "${Q[@]}" -i master.wav -ar 44100 -c:a aac -b:a 160k -f hls -hls_time 4 \
    -hls_playlist_type vod -hls_segment_type fmp4 -hls_fmp4_init_filename init.mp4 \
    -hls_segment_filename 'data%03d.m4s' playlist.m3u8 )
cp "$TMPD"/init.mp4 "$TMPD"/data*.m4s "$OUT"/
ls -l "$OUT"
