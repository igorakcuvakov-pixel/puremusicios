#!/usr/bin/env bash
# Аудиофикстуры плана 06 (форматы новых источников). Нужен ffmpeg с libmp3lame. Старые фикстуры не трогает.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=Packages/Packer/Tests/PackerTests/Fixtures
mkdir -p "$OUT"
ffmpeg -hide_banner -encoders 2>/dev/null | grep -q libmp3lame || { echo "ffmpeg без libmp3lame" >&2; exit 1; }
TMPD="$(mktemp -d)"
trap 'rm -rf "$TMPD"' EXIT
MASTER="$TMPD/master.wav"
Q=(-hide_banner -loglevel error -y)

# Тот же «похожий на музыку» сигнал, что в make-fixtures.sh: 10 с стерео 48 кГц.
L="0.20*sin(2*PI*220*t)+0.12*sin(2*PI*277.18*t)+0.10*sin(2*PI*329.63*t)+0.08*sin(2*PI*1760*t)*exp(-6*mod(t,0.5))+0.03*(2*random(0)-1)"
R="0.20*sin(2*PI*220*t+0.3)+0.12*sin(2*PI*277.18*t)+0.10*sin(2*PI*329.63*t+0.5)+0.08*sin(2*PI*2093*t)*exp(-6*mod(t,0.5))+0.03*(2*random(1)-1)"
ffmpeg "${Q[@]}" -f lavfi -i "aevalsrc=exprs='$L|$R':s=48000:d=10" -c:a pcm_f32le "$MASTER"

# Как Bandcamp: mp3-128, CBR, 44,1 кГц.
ffmpeg "${Q[@]}" -i "$MASTER" -ar 44100 -c:a libmp3lame -b:a 128k "$OUT/mp3-128-10s.mp3"
# Как VBR MP3 у Internet Archive (~190 kbps).
ffmpeg "${Q[@]}" -i "$MASTER" -ar 44100 -c:a libmp3lame -q:a 2 "$OUT/mp3-vbr-10s.mp3"
# FLAC hi-res: 96 кГц / 24 бит, 5 с.
ffmpeg "${Q[@]}" -i "$MASTER" -t 5 -ar 96000 -sample_fmt s32 -bits_per_raw_sample 24 -c:a flac "$OUT/flac-96k24-5s.flac"
# FLAC 5.1 (6 каналов), 48 кГц / 16 бит, 5 с.
ffmpeg "${Q[@]}" -i "$MASTER" -t 5 \
  -filter_complex "pan=5.1|FL=c0|FR=c1|FC=0.5*c0+0.5*c1|LFE=0.1*c0|BL=0.7*c0|BR=0.7*c1" \
  -sample_fmt s16 -c:a flac "$OUT/flac-6ch-5s.flac"
# MP3 с тегами ID3v2.3 для импорта (задача 8).
ffmpeg "${Q[@]}" -i "$MASTER" -t 5 -ar 44100 -c:a libmp3lame -b:a 128k -id3v2_version 3 \
  -metadata title="Звезда по имени Солнце" -metadata artist="Кино" -metadata album="Звезда по имени Солнце" \
  "$OUT/mp3-tagged-5s.mp3"

ls -l "$OUT"/mp3-*.mp3 "$OUT"/flac-96k24-5s.flac "$OUT"/flac-6ch-5s.flac
