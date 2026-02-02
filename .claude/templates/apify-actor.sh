#!/bin/bash
# TEMPLATE_META_START
# name: apify-actor
# description: For workflows that call Apify actors (scrapers, crawlers, automation)
# use_when:
#   - User mentions scraping, crawling, or web data extraction
#   - Workflow involves Apify actors
#   - Long-running operations that need async start + polling
# requires_servers: @apify
# supports_async: true
# supports_parallel: true
# bash_compatible: 3.2+
# TEMPLATE_META_END

# =============================================================================
# PLACEHOLDERS TO REPLACE:
#   [WORKFLOW_NAME]    - Workflow identifier, e.g., "hn-monitor"
#   [WORKFLOW_PURPOSE] - One-line description, e.g., "Monitor Hacker News for mentions"
#   [ACTOR_LIST]       - Comma-separated actor names, e.g., "hacker-news-scraper, google-scraper"
#   [DATE]             - Creation date, e.g., "2026-02-02"
#   [ACTOR_1_ID]       - Full actor ID, e.g., "apify/hacker-news-scraper"
#   [ACTOR_2_ID]       - Second actor ID (DELETE actor2 sections if only one actor needed)
#   [ACTOR_1]          - Short name for logs, e.g., "hn-scraper"
#   [ACTOR_2]          - Short name for logs, e.g., "google-scraper"
#
# DELETION NOTES:
#   - If only ONE actor needed: Delete all lines with "actor2" in variable names
#   - If MORE than two actors: Copy the actor1/actor2 pattern for actor3, actor4, etc.
# =============================================================================

# Workflow: [WORKFLOW_NAME]
# Purpose: [WORKFLOW_PURPOSE]
# Actors: [ACTOR_LIST]
# Created: [DATE]
# NOTE: Bash 3.2 compatible (no associative arrays)

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLAUDE_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$CLAUDE_DIR/common/mcpc-sandbox.sh"

# === Temp Directory with Cleanup ===
TEMP_DIR=$(mktemp -d)
trap "rm -rf '$TEMP_DIR'" EXIT

# === Configuration ===
CONFIG_FILE="$CLAUDE_DIR/config/workflow-preferences.json"
WORKFLOW_KEY="[WORKFLOW_NAME]"

load_config() {
  if [ -f "$CONFIG_FILE" ]; then
    jq -r --arg key "$WORKFLOW_KEY" '.[$key] // {}' "$CONFIG_FILE"
  else
    echo '{}'
  fi
}

CONFIG=$(load_config)

# === Input Parsing ===
PARAM1=""
DRY_RUN=false

while [[ $# -gt 0 ]]; do
  case $1 in
    --dry-run) DRY_RUN=true; shift ;;
    -*) echo "Unknown option: $1" >&2; exit 1 ;;
    *) PARAM1="$1"; shift ;;
  esac
done

if [ -z "$PARAM1" ]; then
  echo "Usage: $0 <input> [--dry-run]" >&2
  exit 1
fi

require_proxies apify || exit 1

# === Dry Run ===
if [ "$DRY_RUN" = true ]; then
  cat << EOF
DRY RUN - Would execute:
  Workflow: [WORKFLOW_NAME]
  Input: $PARAM1
  Actors: [ACTOR_1], [ACTOR_2]
  Estimated cost: ~\$0.XX
EOF
  exit 0
fi

echo "Starting [WORKFLOW_NAME]..." >&2

# === Retry Helper ===
retry_with_backoff() {
  local max_attempts=3 delay=2 attempt=1 result
  while [ $attempt -le $max_attempts ]; do
    if result=$("$@" 2>&1); then
      echo "$result"
      return 0
    fi
    echo "  Retry $attempt/$max_attempts in ${delay}s..." >&2
    sleep $delay
    delay=$((delay * 2))
    attempt=$((attempt + 1))
  done
  echo "$result"
  return 1
}

# === PHASE 1: Start actors (bash 3.2 compatible - no declare -A) ===
echo "Phase 1: Starting actors..." >&2

# Variables for each actor (replace [ACTOR_1], [ACTOR_2] with actual names)
run_id_actor1=""
run_id_actor2=""
status_actor1="SKIPPED"
status_actor2="SKIPPED"
dataset_actor1=""
dataset_actor2=""

# Start Actor 1
echo "  Starting [ACTOR_1]..." >&2
start_result=$(retry_with_backoff mcpc_call --json @apify tools-call call-actor \
  actor:="[ACTOR_1_ID]" \
  input:="{\"param\":\"$PARAM1\"}" \
  async:=true)

run_id_actor1=$(echo "$start_result" | mcpc_extract '.runId')
if [ -n "$run_id_actor1" ] && [ "$run_id_actor1" != "null" ]; then
  status_actor1="RUNNING"
  echo "    Run ID: $run_id_actor1" >&2
else
  status_actor1="FAILED"
  echo "    Failed to start (no runId in response)" >&2
  echo "    Response keys: $(echo "$start_result" | jq 'keys' 2>/dev/null)" >&2
fi

# Start Actor 2
echo "  Starting [ACTOR_2]..." >&2
start_result=$(retry_with_backoff mcpc_call --json @apify tools-call call-actor \
  actor:="[ACTOR_2_ID]" \
  input:="{\"param\":\"$PARAM1\"}" \
  async:=true)

run_id_actor2=$(echo "$start_result" | mcpc_extract '.runId')
if [ -n "$run_id_actor2" ] && [ "$run_id_actor2" != "null" ]; then
  status_actor2="RUNNING"
  echo "    Run ID: $run_id_actor2" >&2
else
  status_actor2="FAILED"
  echo "    Failed to start (no runId in response)" >&2
  echo "    Response keys: $(echo "$start_result" | jq 'keys' 2>/dev/null)" >&2
fi

# === PHASE 2: Poll for completion ===
echo "Phase 2: Polling..." >&2

TIMEOUT=300
START_TIME=$(date +%s)

while true; do
  ELAPSED=$(($(date +%s) - START_TIME))
  [ $ELAPSED -gt $TIMEOUT ] && { echo "Timeout" >&2; break; }

  ALL_DONE=true

  # Poll Actor 1
  if [ "$status_actor1" = "RUNNING" ] && [ -n "$run_id_actor1" ]; then
    result=$(mcpc_call --json @apify tools-call get-actor-run runId:="$run_id_actor1" 2>/dev/null || echo '{}')
    status=$(echo "$result" | mcpc_extract '.status')
    status="${status:-UNKNOWN}"

    if mcpc_is_terminal "$status"; then
      status_actor1="$status"
      if [ "$status" = "SUCCEEDED" ]; then
        dataset_actor1=$(echo "$result" | mcpc_extract '.defaultDatasetId')
      fi
      echo "  actor1: $status" >&2
    else
      ALL_DONE=false
    fi
  fi

  # Poll Actor 2
  if [ "$status_actor2" = "RUNNING" ] && [ -n "$run_id_actor2" ]; then
    result=$(mcpc_call --json @apify tools-call get-actor-run runId:="$run_id_actor2" 2>/dev/null || echo '{}')
    status=$(echo "$result" | mcpc_extract '.status')
    status="${status:-UNKNOWN}"

    if mcpc_is_terminal "$status"; then
      status_actor2="$status"
      if [ "$status" = "SUCCEEDED" ]; then
        dataset_actor2=$(echo "$result" | mcpc_extract '.defaultDatasetId')
      fi
      echo "  actor2: $status" >&2
    else
      ALL_DONE=false
    fi
  fi

  [ "$ALL_DONE" = true ] && break
  echo "  Waiting... (${ELAPSED}s)" >&2
  sleep 5
done

# === PHASE 3: Fetch results ===
echo "Phase 3: Fetching results..." >&2

data_actor1='[]'
data_actor2='[]'

if [ "$status_actor1" = "SUCCEEDED" ] && [ -n "$dataset_actor1" ]; then
  echo "  Fetching actor1 results..." >&2
  if mcpc_call --json @apify tools-call get-actor-output datasetId:="$dataset_actor1" > "$TEMP_DIR/actor1.json" 2>/dev/null; then
    # Try common item paths (actors use different field names)
    data_actor1=$(jq '
      .structuredContent.items //
      .structuredContent.data //
      .structuredContent.results //
      .structuredContent.organicResults //
      []
    ' "$TEMP_DIR/actor1.json" 2>/dev/null || echo '[]')

    # Debug logging
    item_count=$(echo "$data_actor1" | jq 'if type == "array" then length else 0 end' 2>/dev/null || echo "0")
    echo "    Fetched $item_count items" >&2

    if [ "$item_count" -eq 0 ]; then
      echo "    WARNING: actor1 succeeded but returned 0 items" >&2
      echo "    Available keys: $(jq '.structuredContent | keys' "$TEMP_DIR/actor1.json" 2>/dev/null || echo 'unknown')" >&2
    fi
  else
    echo "    Failed to fetch actor1 output" >&2
  fi
fi

if [ "$status_actor2" = "SUCCEEDED" ] && [ -n "$dataset_actor2" ]; then
  echo "  Fetching actor2 results..." >&2
  if mcpc_call --json @apify tools-call get-actor-output datasetId:="$dataset_actor2" > "$TEMP_DIR/actor2.json" 2>/dev/null; then
    data_actor2=$(jq '
      .structuredContent.items //
      .structuredContent.data //
      .structuredContent.results //
      .structuredContent.organicResults //
      []
    ' "$TEMP_DIR/actor2.json" 2>/dev/null || echo '[]')

    item_count=$(echo "$data_actor2" | jq 'if type == "array" then length else 0 end' 2>/dev/null || echo "0")
    echo "    Fetched $item_count items" >&2

    if [ "$item_count" -eq 0 ]; then
      echo "    WARNING: actor2 succeeded but returned 0 items" >&2
      echo "    Available keys: $(jq '.structuredContent | keys' "$TEMP_DIR/actor2.json" 2>/dev/null || echo 'unknown')" >&2
    fi
  else
    echo "    Failed to fetch actor2 output" >&2
  fi
fi

echo "Complete!" >&2

# === Output ===
cat << EOF
{
  "workflow": "[WORKFLOW_NAME]",
  "timestamp": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "input": "$PARAM1",
  "results": {
    "actor1": {"status": "$status_actor1", "data": $data_actor1},
    "actor2": {"status": "$status_actor2", "data": $data_actor2}
  }
}
EOF