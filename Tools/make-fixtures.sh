#!/usr/bin/env bash
# Генерирует аудиофикстуры для тестов Packer. Нужен ffmpeg с libopus.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=Packages/Packer/Tests/PackerTests/Fixtures
mkdir -p "$OUT"
TMPD="$(mktemp -d)"
trap 'rm -rf "$TMPD"' EXIT
MASTER="$TMPD/master.wav"
Q=(-hide_banner -loglevel error -y)

# 10 с стерео «похожего на музыку»: аккорд, перкуссионный тон с затуханием, тихий шум.
L="0.20*sin(2*PI*220*t)+0.12*sin(2*PI*277.18*t)+0.10*sin(2*PI*329.63*t)+0.08*sin(2*PI*1760*t)*exp(-6*mod(t,0.5))+0.03*(2*random(0)-1)"
R="0.20*sin(2*PI*220*t+0.3)+0.12*sin(2*PI*277.18*t)+0.10*sin(2*PI*329.63*t+0.5)+0.08*sin(2*PI*2093*t)*exp(-6*mod(t,0.5))+0.03*(2*random(1)-1)"
ffmpeg "${Q[@]}" -f lavfi -i "aevalsrc=exprs='$L|$R':s=48000:d=10" -c:a pcm_f32le "$MASTER"

# Как YouTube itag 251: Opus ~137 kbps в WebM.
ffmpeg "${Q[@]}" -i "$MASTER" -c:a libopus -b:a 137k -vbr on -application audio "$OUT/opus251-10s.webm"
# Эталонное декодирование того же WebM (ffmpeg учитывает pre-skip и DiscardPadding).
ffmpeg "${Q[@]}" -i "$OUT/opus251-10s.webm" -c:a pcm_s16le -ar 48000 "$OUT/ref-opus251-10s.wav"
# Импорт .opus (Ogg).
ffmpeg "${Q[@]}" -i "$MASTER" -c:a libopus -b:a 128k -vbr on -application audio "$OUT/opus-10s.opus"
# Как itag 140: AAC 44,1 кГц в m4a.
ffmpeg "${Q[@]}" -i "$MASTER" -ar 44100 -c:a aac -b:a 128k "$OUT/aac-10s.m4a"
# Без потерь, 44,1 кГц / 16 бит.
ffmpeg "${Q[@]}" -i "$MASTER" -ar 44100 -sample_fmt s16 -c:a flac "$OUT/flac-10s.flac"
# Мусор с расширением .webm.
printf 'garbage!%.0s' $(seq 1 512) > "$OUT/garbage.webm"

# Варианты для проверки cookie .apple: моно и другие размеры кадра (5 с, libopus WebM + эталонное декодирование).
variant() { # имя, доп. аргументы ffmpeg...
  local name="$1"; shift
  ffmpeg "${Q[@]}" -i "$MASTER" -t 5 "$@" -c:a libopus -vbr on -application audio "$OUT/$name.webm"
  ffmpeg "${Q[@]}" -i "$OUT/$name.webm" -c:a pcm_s16le -ar 48000 "$OUT/ref-$name.wav"
}
variant opus-mono-5s -ac 1 -b:a 96k
variant opus-fd2.5-5s -frame_duration 2.5 -b:a 137k
variant opus-fd10-5s -frame_duration 10 -b:a 137k
variant opus-fd60-5s -frame_duration 60 -b:a 137k

ls -l "$OUT"
