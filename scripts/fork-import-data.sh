#!/usr/bin/env bash
# Copies the official app's data and preferences to the fork. The original stays as it is.
# --two-keys also sets Fn to Bodhan Flex (romanized) and right Command to
# Cohere Transcribe 2 Nano (English), both press to toggle. See FORK.md.
set -euo pipefail

SUPPORT="$HOME/Library/Application Support"
SOURCE="${MUESLI_IMPORT_SOURCE:-$SUPPORT/Muesli}"
TARGET="${MUESLI_IMPORT_TARGET:-$SUPPORT/MuesliFork}"
BACKUPS="${MUESLI_IMPORT_BACKUPS:-$SUPPORT/Muesli Backups}"
STAMP="$(date +%Y%m%d-%H%M%S)"

if pgrep -xq Muesli || pgrep -xq MuesliFork; then
  echo "Quit both muesli and muesli fork first." >&2
  exit 1
fi
[[ -f "$SOURCE/config.json" ]] || { echo "No muesli data in $SOURCE" >&2; exit 1; }

mkdir -p "$BACKUPS"
chmod 700 "$BACKUPS"
rsync -a --exclude '*.sock' "$SOURCE/" "$BACKUPS/Muesli-$STAMP/"
if [[ -d "$TARGET" ]]; then
  mv "$TARGET" "$BACKUPS/MuesliFork-$STAMP"
fi
rsync -a --exclude '*.sock' "$SOURCE/" "$TARGET/"

if [[ -z "${MUESLI_IMPORT_SOURCE:-}" ]]; then
  defaults export com.muesli.app - | defaults import com.muesli.fork -
fi

if [[ "${1:-}" == "--two-keys" ]]; then
  config="$TARGET/config.json"
  updated="$(mktemp "$TARGET/config.XXXXXX")"
  jq --arg id "$(uuidgen)" '
    .dictation_hotkey = {keyCode: 63, label: "Fn"}
    | .dictation_combination_activation = "toggle"
    | .dictation_provider = "local"
    | .stt_backend = "bodhan"
    | .stt_model = "Muesli-HQ/indic-transcribe-flex-coreml"
    | .bodhan_output_mode = "romanized"
    | .additional_dictation_shortcuts = [{
        id: $id,
        hotkey: {keyCode: 54, label: "Right Cmd"},
        activation: "toggle",
        model: "cohere:Muesli-HQ/cohere-transcribe-2.0-nano-mlx-8bit",
        model_options: {cohere_language: "en"}
      }]' "$config" > "$updated"
  chmod 600 "$updated"
  mv "$updated" "$config"
fi

echo "Copied to $TARGET"
echo "Backup in $BACKUPS/Muesli-$STAMP"
