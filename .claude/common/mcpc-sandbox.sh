#!/bin/bash
# Sandbox helper - enforces localhost proxy for all MCP access
#
# AVAILABLE FUNCTIONS:
#   mcpc_call [args]          - Wrapper that routes @session to localhost:port
#   require_proxies [servers] - Validates proxies exist and are healthy
#   mcpc_extract '.path'      - Extracts value from MCP response JSON
#   mcpc_is_terminal $status  - Returns 0 if status is SUCCEEDED/FAILED/ABORTED
#   proxy_healthy $port       - Returns 0 if proxy is responding correctly
#
# USAGE IN WORKFLOWS:
#   source "$CLAUDE_DIR/common/mcpc-sandbox.sh"
#   require_proxies apify notion || exit 1
#   result=$(mcpc_call --json @apify tools-call search-actors keywords:="test")
#   run_id=$(echo "$result" | mcpc_extract '.runId')

CLAUDE_CONFIG_DIR="${CLAUDE_CONFIG_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/config}"
PROXY_CONFIG="$CLAUDE_CONFIG_DIR/mcpc-proxies.json"

# Get MCP server URL for a given name (bash 3.2 compatible - no associative arrays)
get_mcp_url() {
  local server=$1
  case "$server" in
    apify) echo "mcp.apify.com" ;;
    notion) echo "mcp.notion.com/mcp" ;;
    canva) echo "mcp.canva.com/mcp" ;;
    github) echo "mcp.github.com" ;;
    slack) echo "mcp.slack.com" ;;
    *) echo "" ;;
  esac
}

# Get localhost proxy target for a given session name
get_sandbox_target() {
  local session=$1
  local server_name="${session#@}"

  if [ ! -f "$PROXY_CONFIG" ]; then
    echo "ERROR: No proxy config found at $PROXY_CONFIG" >&2
    return 1
  fi

  local port=$(jq -r --arg name "$server_name" '.proxies[$name].port // empty' "$PROXY_CONFIG")

  if [ -z "$port" ]; then
    echo "ERROR: No proxy for '$server_name'" >&2
    return 1
  fi

  echo "localhost:$port"
}

# Sandboxed mcpc call - converts @session to localhost:port
mcpc_call() {
  local args=()
  for arg in "$@"; do
    if [[ "$arg" == @* ]]; then
      local target
      target=$(get_sandbox_target "$arg") || return 1
      args+=("$target")
    else
      args+=("$arg")
    fi
  done
  mcpc "${args[@]}"
}

# Check if a proxy is alive (basic check - port responds)
proxy_alive() {
  local port=$1
  mcpc "localhost:$port" tools-list &>/dev/null
}

# Check if proxy is actually healthy (responds and no auth errors)
# More thorough than proxy_alive - checks the response content
proxy_healthy() {
  local port=$1
  local result
  
  # Try to list tools
  result=$(mcpc --json "localhost:$port" tools-list 2>&1)
  local exit_code=$?
  
  # Check for connection failure
  if [ $exit_code -ne 0 ]; then
    echo "Proxy on port $port not responding" >&2
    return 1
  fi
  
  # Check for auth errors in response
  if echo "$result" | grep -qiE "unauthorized|expired|invalid|authentication"; then
    echo "Proxy on port $port has auth error" >&2
    return 1
  fi
  
  # Check we got actual tools (not an error response)
  local tool_count=$(echo "$result" | jq '.tools | length' 2>/dev/null || echo "0")
  if [ "$tool_count" = "0" ] || [ "$tool_count" = "null" ]; then
    # Some servers might have 0 tools legitimately, so also check for error field
    if echo "$result" | jq -e '.error' &>/dev/null; then
      echo "Proxy on port $port returned error: $(echo "$result" | jq -r '.error')" >&2
      return 1
    fi
  fi
  
  return 0
}

# Get next available port from config
get_next_port() {
  local start=$(jq -r '.port_range.start // 8080' "$PROXY_CONFIG")
  local used=$(jq -r '.proxies | to_entries | map(.value.port) | max // empty' "$PROXY_CONFIG")
  
  if [ -z "$used" ]; then
    echo "$start"
  else
    echo $((used + 1))
  fi
}

# Create a proxy for a server
create_proxy() {
  local server=$1
  local url=$(get_mcp_url "$server")
  
  if [ -z "$url" ]; then
    echo "ERROR: Unknown server '$server'. Known: apify, notion, canva, github, slack" >&2
    return 1
  fi
  
  local port=$(get_next_port)
  
  echo "Creating proxy for $server on port $port..." >&2
  
  if ! mcpc "$url" connect "@${server}-proxy" --proxy "$port" 2>&1; then
    echo "ERROR: Failed to create proxy for $server" >&2
    echo "You may need to authenticate first:" >&2
    echo "  mcpc $url login" >&2
    return 1
  fi
  
  # Update config file
  local tmp_config=$(mktemp)
  jq --arg name "$server" \
     --argjson port "$port" \
     --arg url "$url" \
     '.proxies[$name] = {"port": $port, "url": $url, "created": (now|todate)}' \
     "$PROXY_CONFIG" > "$tmp_config" && mv "$tmp_config" "$PROXY_CONFIG"
  
  echo "Proxy created: $server -> localhost:$port" >&2
  return 0
}

# Validate all required proxies are available and healthy, auto-create if missing
require_proxies() {
  # Ensure config exists
  if [ ! -f "$PROXY_CONFIG" ]; then
    mkdir -p "$(dirname "$PROXY_CONFIG")"
    echo '{"proxies": {}, "port_range": {"start": 8080, "end": 8099}}' > "$PROXY_CONFIG"
  fi
  
  local has_errors=0
  
  for server in "$@"; do
    local port=$(jq -r --arg name "$server" '.proxies[$name].port // empty' "$PROXY_CONFIG" 2>/dev/null)
    
    if [ -z "$port" ]; then
      echo "Proxy for '$server' not found, creating..." >&2
      if ! create_proxy "$server"; then
        has_errors=1
      fi
    elif ! proxy_healthy "$port"; then
      echo "Proxy for '$server' on port $port is unhealthy, recreating..." >&2
      if ! create_proxy "$server"; then
        has_errors=1
      fi
    else
      echo "Proxy for '$server' on port $port is healthy" >&2
    fi
  done
  
  return $has_errors
}

# Export functions for subshells
export -f get_mcp_url get_sandbox_target mcpc_call proxy_alive proxy_healthy get_next_port create_proxy require_proxies
export PROXY_CONFIG

# === MCP Response Extraction Helpers ===
# Handle both structuredContent and markdown-wrapped JSON formats

# Extract value from mcpc response
# Usage: result=$(echo "$response" | mcpc_extract '.runId')
mcpc_extract() {
  local path="${1:-.}"
  local input=$(cat)
  local result
  
  # Try structuredContent first (newer mcpc)
  result=$(echo "$input" | jq -r ".structuredContent | $path // empty" 2>/dev/null)
  if [ -n "$result" ] && [ "$result" != "null" ]; then
    echo "$result"
    return 0
  fi
  
  # Fallback: parse markdown-wrapped JSON from content[0].text
  local text=$(echo "$input" | jq -r '.content[0].text // empty' 2>/dev/null)
  if [ -n "$text" ]; then
    local json=$(echo "$text" | sed -n '/^```json/,/^```$/p' | grep -v '^```')
    if [ -n "$json" ]; then
      result=$(echo "$json" | jq -r "$path // empty" 2>/dev/null)
      if [ -n "$result" ] && [ "$result" != "null" ]; then
        echo "$result"
        return 0
      fi
    fi
  fi
  
  # Return 0 even on failure - callers check the empty output, not the exit code.
  # Returning 1 causes silent crashes in scripts using set -e.
  echo ""
  return 0
}

# Extract to file safely (avoids eval with special characters)
# Usage: echo "$response" | mcpc_extract_file '.items' /tmp/data.json
mcpc_extract_file() {
  local path="$1"
  local outfile="$2"
  local result=$(cat | mcpc_extract "$path")
  
  if [ -n "$result" ] && [ "$result" != "null" ]; then
    echo "$result" > "$outfile"
  else
    echo "null" > "$outfile"
  fi
}

# Check if actor status is terminal (for polling loops)
mcpc_is_terminal() {
  case "$1" in
    SUCCEEDED|FAILED|ABORTED|TIMED-OUT|TIMEOUT) return 0 ;;
    *) return 1 ;;
  esac
}

export -f mcpc_extract mcpc_extract_file mcpc_is_terminal