#!/bin/bash
# TEMPLATE_META_START
# name: mcp-tool-chain
# description: For workflows using any MCP server's tools in sequence
# use_when:
#   - Simple tool calls that return results immediately
#   - Any MCP server (Notion, Slack, custom servers)
#   - Operations don't need async polling
#   - Single MCP server workflows
# dont_use_when:
#   - Long-running Apify actors (use apify-actor template)
#   - Multiple independent data sources (use multi-server-pipeline)
# requires_servers: [SPECIFY_SERVERS]
# supports_async: false
# supports_parallel: false
# TEMPLATE_META_END

# =============================================================================
# PLACEHOLDERS TO REPLACE:
#   [WORKFLOW_NAME]       - Workflow identifier, e.g., "notion-search"
#   [WORKFLOW_PURPOSE]    - One-line description, e.g., "Search Notion for documents"
#   [TOOL_LIST]           - Comma-separated tools, e.g., "notion-search, notion-get-page"
#   [DATE]                - Creation date, e.g., "2026-02-02"
#   [MCP_SERVERS]         - Server list for docs, e.g., "@notion"
#   [SERVER]              - Server name (without @), e.g., "notion"
#   [TOOL_NAME]           - Tool to call, e.g., "notion-search"
#   [STEP_1_DESCRIPTION]  - What step 1 does, e.g., "Search for matching pages"
#   [STEP_2_DESCRIPTION]  - What step 2 does, e.g., "Fetch page content"
#   [STEP_NAME]           - Short name for step, e.g., "Search"
#   [DESCRIPTION]         - Longer description for logging
#
# MODIFICATION NOTES:
#   - Add more steps by copying Step 1/Step 2 pattern
#   - Remove Step 2 if only one tool call needed
#   - Adjust parameter names based on actual tool schema (use mcpc @server tools-get [tool])
# =============================================================================

# Workflow: [WORKFLOW_NAME]
# Purpose: [WORKFLOW_PURPOSE]
# Tools used: [TOOL_LIST]
# Created: [DATE]
# MCP Servers: [MCP_SERVERS]

set -e

# === Sandbox Setup ===
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLAUDE_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$CLAUDE_DIR/common/mcpc-sandbox.sh"
# Optional: Source shared utilities instead of inline versions below
# source "$CLAUDE_DIR/common/retry.sh"      # retry_with_backoff, circuit_breaker_call
# source "$CLAUDE_DIR/common/progress.sh"   # progress_init, step_start, step_done
# source "$CLAUDE_DIR/common/cache.sh"      # cache_read, cache_write, cache_or_exec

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

CONFIG=$(load_config)

# === Input Validation ===
PARAM1=""
DRY_RUN=false

# Parse flags
while [[ $# -gt 0 ]]; do
  case $1 in
    --dry-run) DRY_RUN=true; shift ;;
    -*) echo "Unknown option: $1" >&2; exit 1 ;;
    *) PARAM1="$1"; shift ;;
  esac
done

if [ -z "$PARAM1" ]; then
  echo "Usage: $0 <param> [--dry-run]"
  echo "  --dry-run  Show what would run without executing"
  exit 1
fi

# Validate proxy is available
require_proxies [SERVER] || exit 1

# === Dry Run ===
if [ "$DRY_RUN" = true ]; then
  cat << EOF
DRY RUN - Would execute:
  Workflow: [WORKFLOW_NAME]
  Input: $PARAM1
  Steps:
    1. [STEP_1_DESCRIPTION]
    2. [STEP_2_DESCRIPTION]
  Server: @[SERVER]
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

# === Step 1: [STEP_NAME] ===
echo "Step 1: [DESCRIPTION]..." >&2

result1=$(retry_with_backoff mcpc_call --json @[SERVER] tools-call [TOOL_NAME] \
  param:="$PARAM1")

# Parse result - use mcpc_extract which handles both response formats
data1=$(echo "$result1" | mcpc_extract '.')

# Debug logging
echo "  Step 1 response received ($(echo "$data1" | wc -c | tr -d ' ') bytes)" >&2

# Check for errors
if echo "$data1" | jq -e '.error' &>/dev/null; then
  echo "ERROR in step 1: $(echo "$data1" | jq -r '.error')" >&2
  exit 1
fi

# === Step 2: [STEP_NAME] ===
echo "Step 2: [DESCRIPTION]..." >&2

result2=$(retry_with_backoff mcpc_call --json @[SERVER] tools-call [TOOL_NAME] \
  input:="$data1")

data2=$(echo "$result2" | mcpc_extract '.')

# Debug logging
echo "  Step 2 response received ($(echo "$data2" | wc -c | tr -d ' ') bytes)" >&2

# Check for errors
if echo "$data2" | jq -e '.error' &>/dev/null; then
  echo "ERROR in step 2: $(echo "$data2" | jq -r '.error')" >&2
  exit 1
fi

echo "Workflow complete!" >&2

# === Output Results ===
cat << EOF
{
  "workflow": "[WORKFLOW_NAME]",
  "timestamp": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "input": "$PARAM1",
  "results": {
    "step1": $data1,
    "step2": $data2
  }
}
EOF