#!/bin/bash
# Session recovery utilities for MCP workflows
# Compatible with bash 3.2+ (macOS default)
# Source this file to get automatic session recovery for mcpc calls

# Requires mcpc-sandbox.sh to be sourced first for get_mcp_url and mcpc_call

# Test if a session responds to a basic command
# Usage: session_works @apify
session_works() {
  local session=$1
  mcpc_call --json "$session" tools-list &>/dev/null
}

# Attempt to recover a failed session
# Returns 0 on success, 1 if user intervention needed
# Usage: recover_session @apify
recover_session() {
  local session=$1
  local server_name="${session#@}"
  local url=$(get_mcp_url "$server_name")

  echo "Attempting to recover session $session..." >&2

  # Step 1: Try restart
  if mcpc "$session" restart 2>/dev/null; then
    sleep 2
    if session_works "$session"; then
      echo "Session $session recovered via restart" >&2
      return 0
    fi
  fi

  # Step 2: Close and reconnect
  echo "Restart failed, trying close + reconnect..." >&2
  mcpc "$session" close 2>/dev/null

  if [ -n "$url" ]; then
    if mcpc "$url" connect "$session" 2>/dev/null; then
      sleep 2
      if session_works "$session"; then
        echo "Session $session recovered via reconnect" >&2
        return 0
      fi
    fi
  fi

  # Step 3: Recovery failed
  echo "ERROR: Session $session could not be recovered." >&2
  if [ -n "$url" ]; then
    echo "Please run: mcpc $url login" >&2
  fi
  return 1
}

# Wrapper that calls mcpc_call and auto-retries on auth/session errors
# Usage: result=$(mcpc_call_with_recovery --json @apify tools-call search-actors keywords:="test")
mcpc_call_with_recovery() {
  local result
  local exit_code

  result=$(mcpc_call "$@" 2>&1)
  exit_code=$?

  if [ $exit_code -eq 0 ]; then
    # Check if the response itself contains auth errors
    if ! echo "$result" | grep -qiE "session.*(expired|invalid)|oauth|unauthorized|authentication.*(failed|error)"; then
      echo "$result"
      return 0
    fi
  fi

  # Detect which session from args
  local session=""
  for arg in "$@"; do
    if [[ "$arg" == @* ]]; then
      session="$arg"
      break
    fi
  done

  if [ -z "$session" ]; then
    echo "$result"
    return $exit_code
  fi

  echo "Session error detected for $session, attempting recovery..." >&2

  if recover_session "$session"; then
    # Retry the original command
    mcpc_call "$@"
    return $?
  else
    echo "$result"
    return 1
  fi
}

# Export functions
export -f session_works recover_session mcpc_call_with_recovery
