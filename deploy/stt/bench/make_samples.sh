#!/bin/sh
# Synthesize the Korean benchmark clips with the macOS ko_KR voices (no real recordings).
# Usage: deploy/stt/bench/make_samples.sh OUT_DIR
# Writes OUT_DIR/<voice>-<n>.wav (16 kHz mono PCM16) and OUT_DIR/<voice>-<n>.txt (reference text).
# The clips are generated on demand and never committed. The sentences avoid digits so that
# "아홉 시" vs "9시" (a formatting choice, not a recognition error) does not count as an error.
set -eu
out=${1:?usage: make_samples.sh OUT_DIR}
here=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$out"
for voice in Yuna Jian Sora; do  # the ko_KR voices that ship with macOS or download without a prompt
  say -v '?' | grep -q "^$voice " || { echo "skip $voice (voice not installed)"; continue; }
  n=0
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    n=$((n + 1))
    name=$(echo "$voice" | tr 'A-Z' 'a-z')-$(printf %02d "$n")
    say -v "$voice" -o "$out/$name.wav" --data-format=LEI16@16000 --channels=1 "$line"
    printf '%s\n' "$line" > "$out/$name.txt"
    # a voice that is listed but not downloaded writes an empty file: drop it
    [ "$(wc -c < "$out/$name.wav")" -gt 16000 ] || { rm -f "$out/$name.wav" "$out/$name.txt"; echo "skip $voice (no audio)"; break; }
  done < "$here/sentences_ko.txt"
done
ls "$out"/*.wav | wc -l
