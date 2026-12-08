#!/usr/bin/env bash
# Regenerates Resources/TranscriptionModels.json from the Hugging Face tree API.
# LFS files carry a sha256 oid; the small non-LFS files are downloaded and hashed.
# Requires: curl, jq, shasum.
set -euo pipefail
cd "$(dirname "$0")"

OUT="../../Resources/TranscriptionModels.json"
HF="https://huggingface.co"
MODEL_REPO="argmaxinc/whisperkit-coreml"
TOKENIZER_FILES=( config.json tokenizer_config.json tokenizer.json )

# id | display name | tokenizer repo (WhisperKit ModelUtilities.tokenizerNameForVariant) | fastest compute units on Apple silicon
MODELS=(
  "openai_whisper-large-v3-v20240930_626MB|Large v3 Turbo|openai/whisper-large-v3|neural-engine"
  "openai_whisper-large-v3|Large v3|openai/whisper-large-v3|gpu"
  "openai_whisper-small|Small|openai/whisper-small|neural-engine"
)

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

commit_of() {
  curl -sSf "$HF/api/models/$1" | jq -re .sha
}

tree() {
  local repo="$1" commit="$2" path="$3" recursive="$4"
  curl -sSf -D "$WORK/headers" -o "$WORK/tree.json" "$HF/api/models/$repo/tree/$commit${path:+/$path}?recursive=$recursive"
  if grep -qi '^link:' "$WORK/headers"; then
    echo "tree listing for $repo/$path is paginated" >&2
    exit 1
  fi
}

# files_json <repo> <commit> <wanted-jq-filter> <strip-prefix>: JSON array of {path,url,bytes,sha256}
files_json() {
  local repo="$1" commit="$2" filter="$3" prefix="$4" path bytes oid
  : > "$WORK/files.jsonl"
  while IFS=$'\t' read -r path bytes oid; do
    if [[ "$oid" == "null" ]]; then
      curl -sSfL "$HF/$repo/resolve/$commit/$path" -o "$WORK/blob"
      [[ "$(wc -c < "$WORK/blob" | tr -d ' ')" == "$bytes" ]] || { echo "size mismatch for $path" >&2; exit 1; }
      oid="$(shasum -a 256 "$WORK/blob" | cut -d' ' -f1)"
    fi
    jq -nc --arg path "${path#$prefix}" --arg url "$HF/$repo/resolve/$commit/$path" --argjson bytes "$bytes" --arg sha256 "$oid" \
      '{path: $path, url: $url, bytes: $bytes, sha256: $sha256}' >> "$WORK/files.jsonl"
  done < <(jq -r "$filter | [.path, .size, (.lfs.oid // \"null\")] | @tsv" "$WORK/tree.json")
  [[ -s "$WORK/files.jsonl" ]] || { echo "no files found in $repo" >&2; exit 1; }
  jq -s . "$WORK/files.jsonl"
}

model_commit="$(commit_of "$MODEL_REPO")"
: > "$WORK/models.jsonl"

for entry in "${MODELS[@]}"; do
  IFS='|' read -r id name tokenizer_repo compute <<< "$entry"
  echo "▸ $id" >&2

  tree "$MODEL_REPO" "$model_commit" "$id" true
  model_files="$(files_json "$MODEL_REPO" "$model_commit" '.[] | select(.type == "file")' "$id/")"

  tokenizer_commit="$(commit_of "$tokenizer_repo")"
  tree "$tokenizer_repo" "$tokenizer_commit" "" false
  wanted="$(printf '%s\n' "${TOKENIZER_FILES[@]}" | jq -R . | jq -sc .)"
  tokenizer_files="$(files_json "$tokenizer_repo" "$tokenizer_commit" ".[] | select(.type == \"file\" and (.path | IN($wanted[])))" "")"
  [[ "$(jq length <<< "$tokenizer_files")" == "${#TOKENIZER_FILES[@]}" ]] || { echo "missing tokenizer files in $tokenizer_repo" >&2; exit 1; }
  tokenizer_files="$(jq --arg dest "models/$tokenizer_repo/" 'map(.path = $dest + .path)' <<< "$tokenizer_files")"

  jq -nc --arg id "$id" --arg name "$name" --arg compute "$compute" --arg repo "$MODEL_REPO" --arg commit "$model_commit" \
    --arg tokenizerRepo "$tokenizer_repo" --arg tokenizerCommit "$tokenizer_commit" \
    --argjson files "$model_files" --argjson tokenizerFiles "$tokenizer_files" \
    '{id: $id, name: $name, compute: $compute, bytes: (([$files[].bytes] | add) + ([$tokenizerFiles[].bytes] | add)),
      repo: $repo, commit: $commit, files: $files,
      tokenizer: {repo: $tokenizerRepo, commit: $tokenizerCommit, files: $tokenizerFiles}}' >> "$WORK/models.jsonl"
done

jq -s '{models: .}' "$WORK/models.jsonl" > "$OUT"
echo "✅ Wrote $OUT" >&2
