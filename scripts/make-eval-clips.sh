#!/usr/bin/env bash
# Renders the invented clips in Eval/manifest.json as 16 kHz mono 16-bit WAVs in Eval/clips/.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MANIFEST="$ROOT/Eval/manifest.json"
OUT="$ROOT/Eval/clips"
mkdir -p "$OUT"

# `say` silently falls back to the system voice when a voice is missing.
VOICES="$(say -v '?')"
while IFS= read -r voice; do
  grep -q "^$voice " <<<"$VOICES" || {
    echo "Voice '$voice' is not installed. Add it in System Settings > Accessibility > Spoken Content." >&2
    exit 1
  }
done < <(jq -r '[.[].voice] | unique[]' "$MANIFEST")

count="$(jq length "$MANIFEST")"
for ((i = 0; i < count; i++)); do
  id="$(jq -r ".[$i].id" "$MANIFEST")"
  voice="$(jq -r ".[$i].voice" "$MANIFEST")"
  file="$OUT/$id.wav"
  jq -r ".[$i].script" "$MANIFEST" |
    say -v "$voice" -f - -o "$file" --file-format=WAVE --data-format=LEI16@16000 --channels=1
  info="$(afinfo "$file")"
  grep -q '1 ch, *16000 Hz, .*Int16' <<<"$info" || {
    echo "$file is not 16 kHz mono 16-bit:" >&2
    echo "$info" >&2
    exit 1
  }
  printf '%-26s %6.1f s\n' "$id" "$(awk '/estimated duration/ {print $3}' <<<"$info")"
done
