#!/bin/bash
# TEMPLATE_META_START
# name: multi-server-pipeline
# description: For workflows spanning multiple MCP servers (e.g., scrape with Apify, save to Notion)
# use_when:
#   - Workflow spans multiple MCP servers
#   - Data flows from one server to another
#   - Examples: scrape with Apify then save to Notion
#   - Need to coordinate across different services
# dont_use_when:
#   - Single MCP server workflows (use mcp-tool-chain)
#   - No data transformation between steps
# requires_servers: [SPECIFY_SERVERS]
# supports_async: true
# supports_parallel: true
# TEMPLATE_META_END

# =============================================================================
# PLACEHOLDERS TO REPLACE:
#   [WORKFLOW_NAME]    - Workflow identifier, e.g., "research-to-notion"
#   [WORKFLOW_PURPOSE] - One-line description, e.g., "Research topic and save to Notion"
#   [SERVER_LIST]      - Comma-separated servers, e.g., "@apify, @notion"
#   [DATE]             - Creation date, e.g., "2026-02-02"
#   [SOURCE_SERVER]    - Server to fetch from (without @), e.g., "apify"
#   [DEST_SERVER]      - Server to save to (without @), e.g., "notion"
#   [SOURCE_TOOL]      - Tool for fetching, e.g., "call-actor"
#   [DEST_TOOL]        - Tool for saving, e.g., "notion-create-page"
#   [SOURCE_STEP]      - Description of source step, e.g., "Scrape data"
#   [DEST_STEP]        - Description of dest step, e.g., "Save to Notion"
#   [DEST_TYPE]        - Destination type for format lookup, e.g., "notion"
#
# MODIFICATION NOTES:
#   - Adjust the transform stage based on what data transformation is needed
#   - The destination is optional (can output to stdout instead)
#   - Add more stages by copying the pattern
# =============================================================================

# Workflow: [WORKFLOW_NAME]
# Purpose: [WORKFLOW_PURPOSE]
# Servers: [SERVER_LIST]
# Created: [DATE]
# Pipeline: [SOURCE_SERVER] -> transform -> [DEST_SERVER]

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
WORKFLOW_KEY="[WORKFLOW_NAME]"

# Load config with defaults
load_config() {
  if [ -f "$CONFIG_FILE" ]; then
    jq -r --arg key "$WORKFLOW_KEY" '.[$key] // {}' "$CONFIG_FILE"
  else
    echo '{}'
  fi
}

# Load destination format preferences
get_destination_format() {
  local dest_type=$1
  if [ -f "$CONFIG_FILE" ]; then
    jq -r --arg type "$dest_type" '.destination_formats[$type] // {}' "$CONFIG_FILE"
  else
    echo '{}'
  fi
}

CONFIG=$(load_config)

# === Input Validation ===
PARAM1=""
DRY_RUN=false
DEST_ID=""

# Parse flags
while [[ $# -gt 0 ]]; do
  case $1 in
    --dry-run) DRY_RUN=true; shift ;;
    --dest) DEST_ID="$2"; shift 2 ;;
    -*) echo "Unknown option: $1" >&2; exit 1 ;;
    *) PARAM1="$1"; shift ;;
  esac
done

if [ -z "$PARAM1" ]; then
  echo "Usage: $0 <param> [--dest <destination_id>] [--dry-run]"
  echo "  --dest     Destination ID (e.g., Notion database ID)"
  echo "  --dry-run  Show what would run without executing"
  exit 1
fi

# Validate all required proxies are available
require_proxies [SOURCE_SERVER] [DEST_SERVER] || exit 1

# === Dry Run ===
if [ "$DRY_RUN" = true ]; then
  cat << EOF
DRY RUN - Would execute:
  Workflow: [WORKFLOW_NAME]
  Input: $PARAM1
  Pipeline:
    1. [SOURCE_STEP] via @[SOURCE_SERVER]
    2. Transform data
    3. [DEST_STEP] via @[DEST_SERVER]
  Destination: ${DEST_ID:-"stdout (no --dest specified)"}
  Output: JSON to stdout
EOF
  exit 0
fi

echo "Starting [WORKFLOW_NAME] workflow..." >&2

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
    echo "Attempt $attempt failed, retrying in ${delay}s..." >&2
    sleep $delay
    delay=$((delay * 2))
    attempt=$((attempt + 1))
  done

  echo "ERROR: All $max_attempts attempts failed" >&2
  echo "$result"
  return 1
}

# === STAGE 1: Source Data ===
echo "Stage 1: Fetching from [SOURCE_SERVER]..." >&2

retry_with_backoff mcpc_call --json @[SOURCE_SERVER] tools-call [SOURCE_TOOL] \
  param:="$PARAM1" > "$TEMP_DIR/source.json" 2>/dev/null

# Use mcpc_extract which handles both structuredContent and content[0].text formats
source_data=$(cat "$TEMP_DIR/source.json" | mcpc_extract '.')

# Debug logging
echo "  Source data received ($(echo "$source_data" | wc -c | tr -d ' ') bytes)" >&2

# Check for errors
if echo "$source_data" | jq -e '.error' &>/dev/null; then
  echo "ERROR in source stage: $(echo "$source_data" | jq -r '.error')" >&2
  exit 1
fi

# Log item count if data is array-like
item_count=$(echo "$source_data" | jq 'if type == "object" then (.items // .data // .results // [] | length) elif type == "array" then length else 0 end' 2>/dev/null || echo "0")
echo "  Source data retrieved ($item_count items)" >&2

# === STAGE 2: Transform Data ===
echo "Stage 2: Transforming data..." >&2

# Get destination format preferences
DEST_FORMAT=$(get_destination_format "[DEST_TYPE]")
FORMAT_STYLE=$(echo "$DEST_FORMAT" | jq -r '.style // "structured"')

# Transform based on format preference
case "$FORMAT_STYLE" in
  "structured_sections")
    # Structured format with clear sections
    transformed_data=$(echo "$source_data" | jq '{
      title: "[WORKFLOW_NAME] Results",
      sections: [
        {
          name: "Summary",
          content: .summary // "No summary available"
        },
        {
          name: "Data",
          content: .items // .data // .
        }
      ],
      metadata: {
        source: "[SOURCE_SERVER]",
        timestamp: (now|todate)
      }
    }')
    ;;
  "executive_summary")
    # Brief summary only
    transformed_data=$(echo "$source_data" | jq '{
      summary: (.summary // (.items | length | tostring) + " items retrieved"),
      key_points: (.items[:3] // .data[:3] // []),
      timestamp: (now|todate)
    }')
    ;;
  *)
    # Raw data (default)
    transformed_data="$source_data"
    ;;
esac

echo "  Data transformed (style: $FORMAT_STYLE)" >&2

# === STAGE 3: Destination ===
if [ -n "$DEST_ID" ]; then
  echo "Stage 3: Saving to [DEST_SERVER]..." >&2

  dest_result=$(retry_with_backoff mcpc_call --json @[DEST_SERVER] tools-call [DEST_TOOL] \
    id:="$DEST_ID" \
    data:="$transformed_data")

  # Use mcpc_extract which handles both response formats
  dest_response=$(echo "$dest_result" | mcpc_extract '.')

  # Debug logging
  echo "  Destination response received" >&2

  # Check for errors
  if echo "$dest_response" | jq -e '.error' &>/dev/null; then
    echo "ERROR in destination stage: $(echo "$dest_response" | jq -r '.error')" >&2
    echo "Data was not saved. Raw output follows." >&2
  else
    echo "  Data saved successfully" >&2
  fi
else
  echo "Stage 3: No destination specified, outputting to stdout" >&2
  dest_response='{"status": "not_saved", "reason": "no_destination_specified"}'
fi

echo "Workflow complete!" >&2

# === Output Results ===
cat << EOF
{
  "workflow": "[WORKFLOW_NAME]",
  "timestamp": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "input": "$PARAM1",
  "pipeline": {
    "source": {
      "server": "@[SOURCE_SERVER]",
      "data": $source_data
    },
    "transformed": $transformed_data,
    "destination": {
      "server": "@[DEST_SERVER]",
      "id": "${DEST_ID:-null}",
      "response": $dest_response
    }
  }
}
EOF