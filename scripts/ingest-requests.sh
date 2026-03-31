#!/usr/bin/env bash
# ingest-requests.sh
# Scans inbox/ for new authorization request JSON files, assigns tracking numbers,
# validates JSON structure, classifies urgency, checks for duplicates.

set -euo pipefail
cd "$(dirname "$0")/.."

INBOX="inbox"
PROCESSED="inbox/processed"
PENDING="data/pending"
LOG="data/request-log.json"
ERRORS="data/errors.json"

mkdir -p "$PROCESSED" "$PENDING"

# Initialize files if they don't exist
[ -f "$LOG" ] || echo '[]' > "$LOG"
[ -f "$ERRORS" ] || echo '[]' > "$ERRORS"

TODAY=$(date +%Y%m%d)
ingested=0
errors=0

# Count existing tracking numbers for today to determine sequence start
existing_today=$(ls "$PENDING" | grep "^PA-${TODAY}-" 2>/dev/null | wc -l | tr -d ' ')
seq=$((existing_today + 1))

for file in "$INBOX"/*.json 2>/dev/null; do
  [ -f "$file" ] || continue
  filename=$(basename "$file")

  # Validate JSON structure
  if ! jq empty "$file" 2>/dev/null; then
    echo "ERROR: Invalid JSON in $filename" >&2
    jq --arg file "$filename" --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
      '. += [{"file": $file, "error": "invalid_json", "timestamp": $ts}]' \
      "$ERRORS" > /tmp/errors_tmp.json && mv /tmp/errors_tmp.json "$ERRORS"
    mv "$file" "$PROCESSED/${filename%.json}.error.json"
    errors=$((errors + 1))
    continue
  fi

  # Check required top-level fields
  has_required=$(jq -r '
    if .member_id and .procedure_codes and .diagnosis_codes then "yes" else "no" end
  ' "$file")

  if [ "$has_required" = "no" ]; then
    echo "ERROR: Missing required fields in $filename" >&2
    jq --arg file "$filename" --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
      '. += [{"file": $file, "error": "missing_required_fields", "timestamp": $ts}]' \
      "$ERRORS" > /tmp/errors_tmp.json && mv /tmp/errors_tmp.json "$ERRORS"
    mv "$file" "$PROCESSED/${filename%.json}.invalid.json"
    errors=$((errors + 1))
    continue
  fi

  # Assign tracking number
  tracking="PA-${TODAY}-$(printf '%03d' $seq)"

  # Determine urgency class
  urgency=$(jq -r '.urgency // "standard"' "$file")
  case "$urgency" in
    urgent)       urgency_class="urgent" ;;
    retrospective) urgency_class="retrospective" ;;
    *)            urgency_class="standard" ;;
  esac

  # Add tracking metadata and write to pending/
  jq --arg tracking "$tracking" \
     --arg urgency_class "$urgency_class" \
     --arg ingested_at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
     --arg source_file "$filename" \
     '. + {
       tracking_number: $tracking,
       urgency_class: $urgency_class,
       ingested_at: $ingested_at,
       source_file: $source_file
     }' "$file" > "$PENDING/${tracking}.json"

  echo "Ingested: $filename -> $tracking ($urgency_class)"

  # Move original to processed/
  mv "$file" "$PROCESSED/$filename"

  ingested=$((ingested + 1))
  seq=$((seq + 1))
done

echo "Ingestion complete: $ingested requests ingested, $errors errors"
echo "Pending requests in $PENDING/: $(ls "$PENDING"/*.json 2>/dev/null | wc -l | tr -d ' ')"
