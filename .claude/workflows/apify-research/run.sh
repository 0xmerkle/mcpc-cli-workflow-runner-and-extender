#!/bin/bash
# Workflow: apify-research
# Purpose: Multi-platform research using Apify actors
# Actors used: trudax/reddit-scraper-lite, apidojo/tweet-scraper, apify/google-search-scraper
# Pattern: Async start + polling for true parallel execution
# Compatible with bash 3.2+

set -e

# === Sandbox Setup ===
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLAUDE_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$CLAUDE_DIR/common/mcpc-sandbox.sh"

# === Temp Directory with Cleanup ===
TEMP_DIR=$(mktemp -d)
trap "rm -rf '$TEMP_DIR'" EXIT

# === Configuration ===
CONFIG_FILE="$CLAUDE_DIR/config/workflow-preferences.json"
WORKFLOW_KEY="apify-research"

load_config() {
  if [ -f "$CONFIG_FILE" ]; then
    jq -r --arg key "$WORKFLOW_KEY" '.[$key] // {}' "$CONFIG_FILE"
  else
    echo '{}'
  fi
}

CONFIG=$(load_config)

get_config() {
  local path=$1
  local default=$2
  local value=$(echo "$CONFIG" | jq -r "$path // empty")
  echo "${value:-$default}"
}

# === Input Validation ===
TOPIC=""
DRY_RUN=false

while [[ $# -gt 0 ]]; do
  case $1 in
    --dry-run) DRY_RUN=true; shift ;;
    -*) echo "Unknown option: $1" >&2; exit 1 ;;
    *) TOPIC="$1"; shift ;;
  esac
done

if [ -z "$TOPIC" ]; then
  echo "Usage: $0 <topic> [--dry-run]"
  echo "  --dry-run  Show what would run without executing"
  exit 1
fi

# Validate proxy is available
require_proxies apify || exit 1

# === Get config values ===
REDDIT_MAX_ITEMS=$(get_config '.reddit.maxItems' '10')
REDDIT_SORT=$(get_config '.reddit.sort' 'top')
TWITTER_MAX_ITEMS=$(get_config '.twitter.maxItems' '20')
TWITTER_SORT=$(get_config '.twitter.sort' 'Latest')
GOOGLE_MAX_PAGES=$(get_config '.google.maxPagesPerQuery' '1')
PLATFORMS=$(get_config '.platforms | join(",")' 'reddit,twitter,google')

# === Dry Run ===
if [ "$DRY_RUN" = true ]; then
  cat << EOF
DRY RUN - Would execute:
  Workflow: apify-research
  Topic: $TOPIC
  Platforms: $PLATFORMS
  Actors:
    - trudax/reddit-scraper-lite (maxItems: $REDDIT_MAX_ITEMS, sort: $REDDIT_SORT)
    - apidojo/tweet-scraper (maxItems: $TWITTER_MAX_ITEMS, sort: $TWITTER_SORT)
    - apify/google-search-scraper (maxPages: $GOOGLE_MAX_PAGES)
  Estimated cost: ~\$0.08
EOF
  exit 0
fi

RUN_TRACKER="/tmp/apify-research-runs.json"
echo '{"runs":[]}' > "$RUN_TRACKER"

echo "Researching: $TOPIC" >&2
echo "Platforms: $PLATFORMS" >&2

# === Retry Helper ===
retry_with_backoff() {
  local max_attempts=3
  local delay=2
  local attempt=1
  local result

  while [ $attempt -le $max_attempts ]; do
    if result=$("$@" 2>&1); then
      echo "$result"
      return 0
    fi
    echo "  Attempt $attempt failed, retrying in ${delay}s..." >&2
    sleep $delay
    delay=$((delay * 2))
    attempt=$((attempt + 1))
  done

  echo "ERROR: All $max_attempts attempts failed" >&2
  echo "$result"
  return 1
}

# === Helper to extract run ID from mcpc response ===
# mcpc returns structuredContent.runId for async actor calls
extract_run_id() {
  local response="$1"
  # Try structuredContent first (preferred)
  local run_id=$(echo "$response" | jq -r '.structuredContent.runId // empty' 2>/dev/null)
  if [ -n "$run_id" ] && [ "$run_id" != "null" ]; then
    echo "$run_id"
    return 0
  fi
  # Fallback: parse from text content (older mcpc versions)
  run_id=$(echo "$response" | jq -r '.content[0].text' 2>/dev/null | sed -n 's/.*Run ID: \([A-Za-z0-9]*\).*/\1/p')
  if [ -n "$run_id" ]; then
    echo "$run_id"
    return 0
  fi
  # Last resort: try parsing embedded JSON
  run_id=$(echo "$response" | jq -r '.content[0].text' 2>/dev/null | sed -n 's/.*"id": "\([^"]*\)".*/\1/p' | head -1)
  echo "$run_id"
}

# === Helper to extract dataset ID from run status ===
extract_dataset_id() {
  local response="$1"
  # Try structuredContent first
  local dataset_id=$(echo "$response" | jq -r '.structuredContent.defaultDatasetId // empty' 2>/dev/null)
  if [ -n "$dataset_id" ] && [ "$dataset_id" != "null" ]; then
    echo "$dataset_id"
    return 0
  fi
  # Fallback: parse from text content
  dataset_id=$(echo "$response" | jq -r '.content[0].text' 2>/dev/null | sed -n 's/.*"defaultDatasetId": "\([^"]*\)".*/\1/p')
  echo "$dataset_id"
}

# === Helper to extract status from run response ===
extract_status() {
  local response="$1"
  # Try structuredContent first
  local status=$(echo "$response" | jq -r '.structuredContent.status // empty' 2>/dev/null)
  if [ -n "$status" ] && [ "$status" != "null" ]; then
    echo "$status"
    return 0
  fi
  # Fallback: parse from text content
  status=$(echo "$response" | jq -r '.content[0].text' 2>/dev/null | sed -n 's/.*"status": "\([^"]*\)".*/\1/p' | head -1)
  echo "${status:-UNKNOWN}"
}

# === PHASE 1: Start all actors asynchronously ===
echo "Phase 1: Starting actors (async)..." >&2

# Use simple variables instead of associative arrays (bash 3.2 compatible)
run_id_reddit=""
run_id_twitter=""
run_id_google=""
status_reddit="SKIPPED"
status_twitter="SKIPPED"
status_google="SKIPPED"
dataset_reddit=""
dataset_twitter=""
dataset_google=""

# Reddit
if [[ "$PLATFORMS" == *"reddit"* ]]; then
  echo "  Starting Reddit scraper..." >&2
  reddit_start=$(retry_with_backoff mcpc_call --json @apify tools-call call-actor \
    actor:="trudax/reddit-scraper-lite" \
    input:="{\"searches\":[\"$TOPIC\"],\"searchPosts\":true,\"sort\":\"$REDDIT_SORT\",\"maxItems\":$REDDIT_MAX_ITEMS,\"maxComments\":0,\"proxy\":{\"useApifyProxy\":true,\"apifyProxyGroups\":[\"RESIDENTIAL\"]}}" \
    async:=true)

  run_id_reddit=$(extract_run_id "$reddit_start")
  if [ -n "$run_id_reddit" ]; then
    status_reddit="RUNNING"
    echo "    Run ID: $run_id_reddit" >&2
  else
    status_reddit="FAILED"
    echo "    Failed to start" >&2
  fi
fi

# Twitter
if [[ "$PLATFORMS" == *"twitter"* ]]; then
  echo "  Starting Twitter scraper..." >&2
  twitter_start=$(retry_with_backoff mcpc_call --json @apify tools-call call-actor \
    actor:="apidojo/tweet-scraper" \
    input:="{\"searchTerms\":[\"$TOPIC\"],\"sort\":\"$TWITTER_SORT\",\"maxItems\":$TWITTER_MAX_ITEMS}" \
    async:=true)

  run_id_twitter=$(extract_run_id "$twitter_start")
  if [ -n "$run_id_twitter" ]; then
    status_twitter="RUNNING"
    echo "    Run ID: $run_id_twitter" >&2
  else
    status_twitter="FAILED"
    echo "    Failed to start" >&2
  fi
fi

# Google
if [[ "$PLATFORMS" == *"google"* ]]; then
  echo "  Starting Google scraper..." >&2
  google_start=$(retry_with_backoff mcpc_call --json @apify tools-call call-actor \
    actor:="apify/google-search-scraper" \
    input:="{\"queries\":\"$TOPIC\",\"maxPagesPerQuery\":$GOOGLE_MAX_PAGES}" \
    async:=true)

  run_id_google=$(extract_run_id "$google_start")
  if [ -n "$run_id_google" ]; then
    status_google="RUNNING"
    echo "    Run ID: $run_id_google" >&2
  else
    status_google="FAILED"
    echo "    Failed to start" >&2
  fi
fi

# === PHASE 2: Poll for completion ===
echo "Phase 2: Waiting for completion..." >&2

TIMEOUT=300
START_TIME=$(date +%s)

while true; do
  ELAPSED=$(($(date +%s) - START_TIME))
  if [ $ELAPSED -gt $TIMEOUT ]; then
    echo "WARNING: Timeout after ${TIMEOUT}s, proceeding with partial results" >&2
    break
  fi

  ALL_DONE=true

  # Poll Reddit
  if [ "$status_reddit" = "RUNNING" ] && [ -n "$run_id_reddit" ]; then
    status_result=$(mcpc_call --json @apify tools-call get-actor-run runId:="$run_id_reddit" 2>/dev/null || echo '{}')
    status=$(extract_status "$status_result")
    if [ "$status" = "SUCCEEDED" ]; then
      status_reddit="SUCCEEDED"
      dataset_reddit=$(extract_dataset_id "$status_result")
      echo "  reddit: SUCCEEDED (dataset: $dataset_reddit)" >&2
    elif [ "$status" = "FAILED" ] || [ "$status" = "ABORTED" ]; then
      status_reddit="FAILED"
      echo "  reddit: $status" >&2
    else
      ALL_DONE=false
    fi
  fi

  # Poll Twitter
  if [ "$status_twitter" = "RUNNING" ] && [ -n "$run_id_twitter" ]; then
    status_result=$(mcpc_call --json @apify tools-call get-actor-run runId:="$run_id_twitter" 2>/dev/null || echo '{}')
    status=$(extract_status "$status_result")
    if [ "$status" = "SUCCEEDED" ]; then
      status_twitter="SUCCEEDED"
      dataset_twitter=$(extract_dataset_id "$status_result")
      echo "  twitter: SUCCEEDED (dataset: $dataset_twitter)" >&2
    elif [ "$status" = "FAILED" ] || [ "$status" = "ABORTED" ]; then
      status_twitter="FAILED"
      echo "  twitter: $status" >&2
    else
      ALL_DONE=false
    fi
  fi

  # Poll Google
  if [ "$status_google" = "RUNNING" ] && [ -n "$run_id_google" ]; then
    status_result=$(mcpc_call --json @apify tools-call get-actor-run runId:="$run_id_google" 2>/dev/null || echo '{}')
    status=$(extract_status "$status_result")
    if [ "$status" = "SUCCEEDED" ]; then
      status_google="SUCCEEDED"
      dataset_google=$(extract_dataset_id "$status_result")
      echo "  google: SUCCEEDED (dataset: $dataset_google)" >&2
    elif [ "$status" = "FAILED" ] || [ "$status" = "ABORTED" ]; then
      status_google="FAILED"
      echo "  google: $status" >&2
    else
      ALL_DONE=false
    fi
  fi

  if [ "$ALL_DONE" = true ]; then
    break
  fi

  echo "  Waiting... (${ELAPSED}s elapsed)" >&2
  sleep 5
done

# === PHASE 3: Fetch results ===
echo "Phase 3: Fetching results..." >&2

reddit_data='[]'
twitter_data='[]'
google_data='[]'

if [ "$status_reddit" = "SUCCEEDED" ] && [ -n "$dataset_reddit" ]; then
  echo "  Fetching Reddit results..." >&2
  if mcpc_call --json @apify tools-call get-actor-output datasetId:="$dataset_reddit" > "$TEMP_DIR/reddit.json" 2>/dev/null; then
    reddit_data=$(jq '.structuredContent.items // []' "$TEMP_DIR/reddit.json" 2>/dev/null || echo '[]')
  fi
fi

if [ "$status_twitter" = "SUCCEEDED" ] && [ -n "$dataset_twitter" ]; then
  echo "  Fetching Twitter results..." >&2
  if mcpc_call --json @apify tools-call get-actor-output datasetId:="$dataset_twitter" > "$TEMP_DIR/twitter.json" 2>/dev/null; then
    twitter_data=$(jq '.structuredContent.items // []' "$TEMP_DIR/twitter.json" 2>/dev/null || echo '[]')
  fi
fi

if [ "$status_google" = "SUCCEEDED" ] && [ -n "$dataset_google" ]; then
  echo "  Fetching Google results..." >&2
  if mcpc_call --json @apify tools-call get-actor-output datasetId:="$dataset_google" > "$TEMP_DIR/google.json" 2>/dev/null; then
    google_data=$(jq '.structuredContent.items // []' "$TEMP_DIR/google.json" 2>/dev/null || echo '[]')
  fi
fi

echo "Research complete!" >&2

# === Output Results ===
OUTPUT=$(cat << EOF
{
  "workflow": "apify-research",
  "topic": "$TOPIC",
  "timestamp": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "platforms": {
    "reddit": {
      "status": "$status_reddit",
      "runId": "${run_id_reddit:-null}",
      "datasetId": "${dataset_reddit:-null}",
      "data": $reddit_data
    },
    "twitter": {
      "status": "$status_twitter",
      "runId": "${run_id_twitter:-null}",
      "datasetId": "${dataset_twitter:-null}",
      "data": $twitter_data
    },
    "google": {
      "status": "$status_google",
      "runId": "${run_id_google:-null}",
      "datasetId": "${dataset_google:-null}",
      "data": $google_data
    }
  }
}
EOF
)

echo "$OUTPUT"